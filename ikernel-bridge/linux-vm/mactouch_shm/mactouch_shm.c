#include <linux/module.h>
#include <linux/miscdevice.h>
#include <linux/fs.h>
#include <linux/mm.h>

static unsigned long region_base = 0x240000000UL;
static unsigned long region_size = 0x40000000UL;   /* 1024 MiB */
static unsigned long surface_base = 0x280000000UL;
static unsigned long surface_size = 0x10000000UL;  /* 256 MiB */

module_param(region_base, ulong, 0444);
module_param(region_size, ulong, 0444);
module_param(surface_base, ulong, 0444);
module_param(surface_size, ulong, 0444);

static int map_range(struct vm_area_struct *vma, unsigned long base, unsigned long total)
{
    unsigned long off = vma->vm_pgoff << PAGE_SHIFT;
    unsigned long len = vma->vm_end - vma->vm_start;

    if (off >= total || len > total - off)
        return -EINVAL;

    /* Normal cacheable WB memory (MT_NORMAL): zero page cache, allows unaligned ARM64 NEON/64-bit accesses */
    vma->vm_page_prot = vm_get_page_prot(vma->vm_flags);
    return remap_pfn_range(vma, vma->vm_start, (base + off) >> PAGE_SHIFT, len, vma->vm_page_prot);
}

static int region_mmap(struct file *filp, struct vm_area_struct *vma)
{
    return map_range(vma, region_base, region_size);
}

static int surface_mmap(struct file *filp, struct vm_area_struct *vma)
{
    return map_range(vma, surface_base, surface_size);
}

static const struct file_operations region_fops = {
    .owner = THIS_MODULE,
    .mmap  = region_mmap,
};

static const struct file_operations surface_fops = {
    .owner = THIS_MODULE,
    .mmap  = surface_mmap,
};

static struct miscdevice region_dev = {
    .minor = MISC_DYNAMIC_MINOR,
    .name  = "mactouch_region",
    .fops  = &region_fops,
    .mode  = 0666,
};

static struct miscdevice surface_dev = {
    .minor = MISC_DYNAMIC_MINOR,
    .name  = "mactouch_surface",
    .fops  = &surface_fops,
    .mode  = 0666,
};

static int __init mactouch_shm_init(void)
{
    int rc = misc_register(&region_dev);
    if (rc) return rc;
    rc = misc_register(&surface_dev);
    if (rc) {
        misc_deregister(&region_dev);
        return rc;
    }
    pr_info("mactouch_shm: /dev/mactouch_region @0x%lx (%lu MiB), /dev/mactouch_surface @0x%lx (%lu MiB)\n",
            region_base, region_size >> 20, surface_base, surface_size >> 20);
    return 0;
}

static void __exit mactouch_shm_exit(void)
{
    misc_deregister(&surface_dev);
    misc_deregister(&region_dev);
}

module_init(mactouch_shm_init);
module_exit(mactouch_shm_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Zero-copy cacheable NVDIMM mmap bridge for mac-touch-vm");
