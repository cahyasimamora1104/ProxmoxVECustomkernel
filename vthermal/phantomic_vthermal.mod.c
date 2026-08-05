#include <linux/module.h>
#include <linux/export-internal.h>
#include <linux/compiler.h>

MODULE_INFO(name, KBUILD_MODNAME);

__visible struct module __this_module
__section(".gnu.linkonce.this_module") = {
	.name = KBUILD_MODNAME,
	.init = init_module,
#ifdef CONFIG_MODULE_UNLOAD
	.exit = cleanup_module,
#endif
	.arch = MODULE_ARCH_INIT,
};



static const struct modversion_info ____versions[]
__used __section("__versions") = {
	{ 0xe4dd8646, "platform_device_unregister" },
	{ 0xe8213e80, "_printk" },
	{ 0xbd03ed67, "__ref_stack_chk_guard" },
	{ 0x16c69857, "platform_device_register_full" },
	{ 0x73f71352, "hwmon_device_register_with_groups" },
	{ 0xd272d446, "__stack_chk_fail" },
	{ 0xd272d446, "__fentry__" },
	{ 0xdd6830c7, "sysfs_emit" },
	{ 0xd272d446, "__x86_return_thunk" },
	{ 0x8d962eaa, "hwmon_device_unregister" },
	{ 0x1e52d360, "module_layout" },
};

static const u32 ____version_ext_crcs[]
__used __section("__version_ext_crcs") = {
	0xe4dd8646,
	0xe8213e80,
	0xbd03ed67,
	0x16c69857,
	0x73f71352,
	0xd272d446,
	0xd272d446,
	0xdd6830c7,
	0xd272d446,
	0x8d962eaa,
	0x1e52d360,
};
static const char ____version_ext_names[]
__used __section("__version_ext_names") =
	"platform_device_unregister\0"
	"_printk\0"
	"__ref_stack_chk_guard\0"
	"platform_device_register_full\0"
	"hwmon_device_register_with_groups\0"
	"__stack_chk_fail\0"
	"__fentry__\0"
	"sysfs_emit\0"
	"__x86_return_thunk\0"
	"hwmon_device_unregister\0"
	"module_layout\0"
;

MODULE_INFO(depends, "");


MODULE_INFO(srcversion, "541A08668B4E5CA8F0744D5");
