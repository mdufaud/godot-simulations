#pragma once

#include <cstdint>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace pp
{

// VK_EXT_memory_budget for the device Godot renders with. The handles come from
// RenderingDevice.get_driver_resource; Vulkan is reached through the loader Godot
// already loaded, so no Vulkan SDK is needed to build this.
class VulkanMemoryBudget : public godot::RefCounted
{
    GDCLASS(VulkanMemoryBudget, godot::RefCounted)

protected:
    static void _bind_methods();

public:
    // {heap_bytes, budget_bytes, usage_bytes} summed over the device-local heaps, or an empty
    // Dictionary when the loader, the entry points or the extension are missing.
    [[nodiscard]] godot::Dictionary query(int64_t instance, int64_t physical_device) const;
};

} // namespace pp
