#!/usr/bin/env bash
# Builds addons/physics_native/bin/libphysics_native and makes sure the project loads it.
# Usage: native/build.sh [template_debug|template_release]   (default template_debug:
# editor, gates, probes; template_release: what a release export ships)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TARGET="${1:-template_debug}"
EXTENSION="res://addons/physics_native/physics_native.gdextension"
LIBRARY="${PROJECT_DIR}/addons/physics_native/bin/libphysics_native.linux.${TARGET}.x86_64.so"

if [[ "${TARGET}" != template_debug && "${TARGET}" != template_release ]]; then
    printf 'Error: unknown target %s (template_debug or template_release)\n' "${TARGET}" >&2
    exit 2
fi
if [[ ! -f "${SCRIPT_DIR}/godot-cpp/SConstruct" ]]; then
    printf 'Error: %s\n' "godot-cpp is missing: git submodule update --init native/godot-cpp" >&2
    exit 1
fi

# SCons alone takes a second to find nothing to do; the runner calls this on every run.
if [[ ! -f "${LIBRARY}" ]] || [[ -n "$(find "${SCRIPT_DIR}/src" "${SCRIPT_DIR}/SConstruct" \
        "${SCRIPT_DIR}/godot-cpp" -newer "${LIBRARY}" -type f -print -quit)" ]]; then
    scons -C "${SCRIPT_DIR}" -Q -j"$(nproc)" target="${TARGET}" optimize=speed
    # SCons compares contents: a touched but unchanged source leaves the library's date behind.
    touch "${LIBRARY}"
fi

# The sky is fetched last, so its absence means the asset fetch never completed.
if [[ ! -f "${PROJECT_DIR}/resources/river/river_sky_4k.hdr" ]]; then
    "${PROJECT_DIR}/tools/fetch_assets.py"
fi

# Outside the editor Godot loads only the extensions .godot/extension_list.cfg names,
# and only an editor scan writes that file.
# A plain game launch never imports, so an asset without its .import has no loader.
unimported="$(find "${PROJECT_DIR}/resources/rocks" "${PROJECT_DIR}/resources/river" \
    "${PROJECT_DIR}/resources/materials" -type f \( -name '*.gltf' -o -name '*.hdr' -o -name '*.jpg' \) \
    -exec sh -c '[ ! -f "$1.import" ]' _ {} \; -print -quit 2>/dev/null || true)"
# A class_name is only resolvable once an import scan has written it to the class cache.
cache="${PROJECT_DIR}/.godot/global_script_class_cache.cfg"
declared="$(cd "${PROJECT_DIR}" && rg --no-ignore -g '*.gd' -g '!native/**' -g '!tmp/**' -g '!android/**' -or '$1' '^class_name\s+(\w+)' . \
    | sed -E 's#^\./([^:]*):(.*)$#\2 res://\1#' | sort || true)"
cached="$(awk -F'"' '/^"class": &/{c=$4} /^"path": /{print c, $4}' "${cache}" 2>/dev/null | sort || true)"
missing_uid="$(cd "${PROJECT_DIR}" && find . \( -path ./.godot -o -path ./.git -o -path ./native -o -path ./tmp -o -path ./android \) -prune \
    -o -type f \( -name '*.gd' -o -name '*.gdshader' -o -name '*.gdshaderinc' \) \
    -exec sh -c '[ ! -f "$1.uid" ]' _ {} \; -print -quit)"
if [[ -n "${unimported}" || "${declared}" != "${cached}" || -n "${missing_uid}" ]] \
        || ! grep -qxF -- "${EXTENSION}" "${PROJECT_DIR}/.godot/extension_list.cfg" 2>/dev/null; then
    "${PROJECT_DIR}/tools/import.sh"
fi
