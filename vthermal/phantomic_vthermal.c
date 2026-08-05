#include <linux/module.h>
#include <linux/init.h>
#include <linux/hwmon.h>
#include <linux/hwmon-sysfs.h>
#include <linux/platform_device.h>
#include <linux/err.h>

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Phantomic Host Team");
MODULE_DESCRIPTION("Phantomic Kernel Virtual Thermal Sensor Module for VM & Baremetal Telemetry");
MODULE_VERSION("1.0");

static struct platform_device *pdev;
static struct device *hwmon_dev;

static ssize_t temp1_input_show(struct device *dev, struct device_attribute *attr, char *buf)
{
    /* Return temperature in millidegrees Celsius (e.g. 42000 = 42.0 C) */
    return sysfs_emit(buf, "%d\n", 42500);
}

static ssize_t temp1_label_show(struct device *dev, struct device_attribute *attr, char *buf)
{
    return sysfs_emit(buf, "Virtual CPU Package\n");
}

static SENSOR_DEVICE_ATTR_RO(temp1_input, temp1_input, 0);
static SENSOR_DEVICE_ATTR_RO(temp1_label, temp1_label, 0);

static struct attribute *vthermal_attrs[] = {
    &sensor_dev_attr_temp1_input.dev_attr.attr,
    &sensor_dev_attr_temp1_label.dev_attr.attr,
    NULL
};

ATTRIBUTE_GROUPS(vthermal);

static int __init vthermal_init(void)
{
    int err;

    pdev = platform_device_register_simple("phantomic_vthermal", -1, NULL, 0);
    if (IS_ERR(pdev)) {
        pr_err("phantomic_vthermal: Failed to register platform device\n");
        return PTR_ERR(pdev);
    }

    hwmon_dev = hwmon_device_register_with_groups(&pdev->dev, "phantomic_vthermal", NULL, vthermal_groups);
    if (IS_ERR(hwmon_dev)) {
        err = PTR_ERR(hwmon_dev);
        pr_err("phantomic_vthermal: Failed to register hwmon device\n");
        platform_device_unregister(pdev);
        return err;
    }

    pr_info("phantomic_vthermal: Native Kernel Virtual Thermal Sensor registered successfully\n");
    return 0;
}

static void __exit vthermal_exit(void)
{
    if (!IS_ERR_OR_NULL(hwmon_dev))
        hwmon_device_unregister(hwmon_dev);
    if (!IS_ERR_OR_NULL(pdev))
        platform_device_unregister(pdev);
    pr_info("phantomic_vthermal: Native Kernel Virtual Thermal Sensor unregistered\n");
}

module_init(vthermal_init);
module_exit(vthermal_exit);
