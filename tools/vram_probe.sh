#!/usr/bin/env bash
# VRAM each demo needs per quality tier (tools/vram_probe.gd), measured on the
# virtual Wayland display with the real GPU, one process per demo and tier.
#
#   tools/vram_probe.sh                          # every demo and tier, print only
#   tools/vram_probe.sh write=1                  # ... and rewrite those table entries
#   tools/vram_probe.sh check=1 smoke_demo       # re-measure, fail when the table is off
#   tools/vram_probe.sh tiers=0,3 seconds=20 fluid_demo
#
# Run it on an otherwise idle GPU: the counter is this process's own allocations,
# but a starved card can delay frees. Results land in $LOG_DIR/results.txt.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
GODOT="${GODOT:-godot}"
TIMEOUT="${TIMEOUT:-240}"
LOG_DIR="${LOG_DIR:-${TMPDIR:-/tmp}/physics-test-vram-$$}"

mode="print"
seconds="10"
tiers=""
demos=()
for arg in "$@"; do
	case "$arg" in
		write=1) mode="write" ;;
		check=1) mode="check" ;;
		seconds=*) seconds="${arg#seconds=}" ;;
		tiers=*) tiers="${arg#tiers=}" ;;
		*=*) printf 'Error: unknown argument %s\n' "$arg" >&2; exit 2 ;;
		*) demos+=("$arg") ;;
	esac
done

mkdir -p "$LOG_DIR"
LOG_DIR="$(cd "$LOG_DIR" && pwd)"
RESULTS="$LOG_DIR/results.txt"
: >"$RESULTS"

mkdir -p "$PROJECT_DIR/.godot"
exec 9>>"$PROJECT_DIR/.godot/import.lock"
flock -s 9

# shellcheck source=../tests/virtual_display.sh
source "$PROJECT_DIR/tests/virtual_display.sh"

owns_display=0
cleanup() {
	local status=$?
	if (( owns_display )); then
		physics_test_display_stop
	fi
	exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

list_output="$LOG_DIR/list.stdout.log"
if ! physics_test_run_process "$TIMEOUT" '^VRAM LIST DONE$' "$list_output" \
	"$GODOT" --headless --path "$PROJECT_DIR" --log-file "$LOG_DIR/list.godot.log" \
		res://tools/vram_probe.tscn -- list=1; then
	printf 'Error: could not list the demos (%s)\n' "$list_output" >&2
	exit 1
fi
declare -A tier_count=()
while read -r _ _ key count; do
	tier_count["$key"]="${count#tiers=}"
done < <(grep '^VRAM DEMO ' "$list_output")
if (( ${#demos[@]} == 0 )); then
	mapfile -t demos < <(grep '^VRAM DEMO ' "$list_output" | cut -d' ' -f3)
fi

if ! physics_test_display_ready; then
	physics_test_display_start "$LOG_DIR/virtual-display.log" || exit 1
	owns_display=1
fi

failed=0
for demo in "${demos[@]}"; do
	if [[ -z "${tier_count[$demo]:-}" ]]; then
		printf 'Error: unknown demo %s\n' "$demo" >&2
		exit 2
	fi
	demo_tiers=()
	if [[ -n "$tiers" ]] && (( tier_count[$demo] > 1 )); then
		IFS=',' read -r -a demo_tiers <<<"$tiers"
	else
		for (( t = 0; t < tier_count[$demo]; t++ )); do demo_tiers+=("$t"); done
	fi
	for tier in "${demo_tiers[@]}"; do
		output="$LOG_DIR/${demo}-${tier}.stdout.log"
		status=0
		physics_test_run_process "$TIMEOUT" '^VRAM MEASURE DONE$' "$output" \
			env -u DISPLAY ${PHYSICS_TEST_X11_DISPLAY:+"DISPLAY=$PHYSICS_TEST_X11_DISPLAY"} \
			XDG_RUNTIME_DIR="$PHYSICS_TEST_XDG_RUNTIME_DIR" \
			WAYLAND_DISPLAY="$PHYSICS_TEST_WAYLAND_DISPLAY" \
			"$GODOT" --path "$PROJECT_DIR" \
				--display-driver "$PHYSICS_TEST_DISPLAY_DRIVER" \
				--rendering-driver "$PHYSICS_TEST_RENDERING_DRIVER" \
				--audio-driver "$PHYSICS_TEST_AUDIO_DRIVER" --fixed-fps 30 --max-fps 30 --disable-vsync \
				--resolution 2560x1440 \
				--log-file "$LOG_DIR/${demo}-${tier}.godot.log" \
				res://tools/vram_probe.tscn -- "demo=$demo" "tier=$tier" "seconds=$seconds" || status=$?
		if (( status == 0 )) && grep -q '^VRAM RESULT ' "$output"; then
			grep '^VRAM RESULT ' "$output" | tee -a "$RESULTS"
		else
			grep '^VRAM FAIL' "$output" || printf 'VRAM FAIL demo=%s tier=%s %s (%s)\n' \
				"$demo" "$tier" "$(physics_test_describe_status "$status")" "$output"
			failed=1
		fi
	done
done

if [[ "$mode" != "print" ]]; then
	table_output="$LOG_DIR/table.stdout.log"
	status=0
	physics_test_run_process "$TIMEOUT" '^VRAM (WRITE|CHECK) ' "$table_output" \
		"$GODOT" --headless --path "$PROJECT_DIR" --log-file "$LOG_DIR/table.godot.log" \
			res://tools/vram_probe.tscn -- "results=$RESULTS" "check=$([[ "$mode" == check ]] && echo 1 || echo 0)" \
		|| status=$?
	grep -E '^VRAM (WRITE|CHECK|OFF|FAIL)' "$table_output" || printf 'VRAM FAIL table step %s\n' \
		"$(physics_test_describe_status "$status")"
	(( status == 0 )) || failed=1
fi
printf 'Logs: %s\n' "$LOG_DIR"
exit "$failed"
