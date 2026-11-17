#include "vulkan_memory_budget.hpp"

#include <array>
#include <bit>
#include <cstdint>
#include <string_view>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#include <godot_cpp/core/class_db.hpp>

namespace pp
{

namespace
{

// The subset of vulkan_core.h this query needs, with the registry's values.
using VkInstance = struct VkInstance_T *;
using VkPhysicalDevice = struct VkPhysicalDevice_T *;
using VkVoidFunction = void (*)();
using GetInstanceProcAddr = VkVoidFunction (*)(VkInstance, const char *);

constexpr uint32_t max_memory_types = 32;
constexpr uint32_t max_memory_heaps = 16;
constexpr uint32_t max_extension_name_size = 256;
constexpr int32_t structure_type_memory_properties_2 = 1000059006;
constexpr int32_t structure_type_memory_budget_properties = 1000237000;
constexpr uint32_t memory_heap_device_local_bit = 0x1;
constexpr std::string_view memory_budget_extension = "VK_EXT_memory_budget";

struct VkMemoryType
{
    uint32_t property_flags = 0;
    uint32_t heap_index = 0;
};

struct VkMemoryHeap
{
    uint64_t size = 0;
    uint32_t flags = 0;
};

struct VkPhysicalDeviceMemoryProperties
{
    uint32_t memory_type_count = 0;
    std::array<VkMemoryType, max_memory_types> memory_types{};
    uint32_t memory_heap_count = 0;
    std::array<VkMemoryHeap, max_memory_heaps> memory_heaps{};
};

struct VkPhysicalDeviceMemoryBudgetProperties
{
    int32_t s_type = structure_type_memory_budget_properties;
    void *next = nullptr;
    std::array<uint64_t, max_memory_heaps> heap_budget{};
    std::array<uint64_t, max_memory_heaps> heap_usage{};
};

struct VkPhysicalDeviceMemoryProperties2
{
    int32_t s_type = structure_type_memory_properties_2;
    void *next = nullptr;
    VkPhysicalDeviceMemoryProperties memory_properties{};
};

struct VkExtensionProperties
{
    std::array<char, max_extension_name_size> extension_name{};
    uint32_t spec_version = 0;
};

using GetPhysicalDeviceMemoryProperties2 = void (*)(VkPhysicalDevice, VkPhysicalDeviceMemoryProperties2 *);
using EnumerateDeviceExtensionProperties = int32_t (*)(VkPhysicalDevice, const char *, uint32_t *,
                                                       VkExtensionProperties *);

// Godot has already loaded the loader, so this only takes a reference to it; the
// reference is kept for the process lifetime.
GetInstanceProcAddr loader_entry()
{
#ifdef _WIN32
    HMODULE module = LoadLibraryA("vulkan-1.dll");
    if (module == nullptr)
        return nullptr;
    return std::bit_cast<GetInstanceProcAddr>(GetProcAddress(module, "vkGetInstanceProcAddr"));
#else
#ifdef __ANDROID__
    void *module = dlopen("libvulkan.so", RTLD_NOW | RTLD_LOCAL);
#else
    void *module = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);
#endif
    if (module == nullptr)
        return nullptr;
    return std::bit_cast<GetInstanceProcAddr>(dlsym(module, "vkGetInstanceProcAddr"));
#endif
}

bool has_extension(EnumerateDeviceExtensionProperties enumerate, VkPhysicalDevice device, std::string_view name)
{
    uint32_t count = 0;
    if (enumerate(device, nullptr, &count, nullptr) != 0 || count == 0)
        return false;
    std::vector<VkExtensionProperties> extensions(count);
    if (enumerate(device, nullptr, &count, extensions.data()) < 0)
        return false;
    for (uint32_t i = 0; i < count; ++i)
        if (std::string_view(extensions[i].extension_name.data()) == name)
            return true;
    return false;
}

} // namespace

godot::Dictionary VulkanMemoryBudget::query(int64_t instance, int64_t physical_device) const
{
    godot::Dictionary result;
    if (instance == 0 || physical_device == 0)
        return result;
    static const GetInstanceProcAddr get_proc = loader_entry();
    if (get_proc == nullptr)
        return result;
    const auto vk_instance = std::bit_cast<VkInstance>(static_cast<uintptr_t>(instance));
    const auto vk_device = std::bit_cast<VkPhysicalDevice>(static_cast<uintptr_t>(physical_device));

    VkVoidFunction properties_fn = get_proc(vk_instance, "vkGetPhysicalDeviceMemoryProperties2");
    if (properties_fn == nullptr)
        properties_fn = get_proc(vk_instance, "vkGetPhysicalDeviceMemoryProperties2KHR");
    const VkVoidFunction enumerate_fn = get_proc(vk_instance, "vkEnumerateDeviceExtensionProperties");
    if (properties_fn == nullptr || enumerate_fn == nullptr)
        return result;
    if (!has_extension(std::bit_cast<EnumerateDeviceExtensionProperties>(enumerate_fn), vk_device,
                       memory_budget_extension))
        return result;

    VkPhysicalDeviceMemoryBudgetProperties budget;
    VkPhysicalDeviceMemoryProperties2 properties;
    properties.next = &budget;
    std::bit_cast<GetPhysicalDeviceMemoryProperties2>(properties_fn)(vk_device, &properties);

    uint64_t heap_bytes = 0;
    uint64_t budget_bytes = 0;
    uint64_t usage_bytes = 0;
    const VkPhysicalDeviceMemoryProperties &memory = properties.memory_properties;
    for (uint32_t heap = 0; heap < memory.memory_heap_count && heap < max_memory_heaps; ++heap)
    {
        if ((memory.memory_heaps[heap].flags & memory_heap_device_local_bit) == 0)
            continue;
        heap_bytes += memory.memory_heaps[heap].size;
        budget_bytes += budget.heap_budget[heap];
        usage_bytes += budget.heap_usage[heap];
    }
    if (budget_bytes == 0)
        return result;
    result["heap_bytes"] = static_cast<int64_t>(heap_bytes);
    result["budget_bytes"] = static_cast<int64_t>(budget_bytes);
    result["usage_bytes"] = static_cast<int64_t>(usage_bytes);
    return result;
}

void VulkanMemoryBudget::_bind_methods()
{
    godot::ClassDB::bind_method(godot::D_METHOD("query", "instance", "physical_device"), &VulkanMemoryBudget::query);
}

} // namespace pp
