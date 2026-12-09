# Local patches

Layout used by crosstool-NG (`CT_LOCAL_PATCH_DIR`):

    patches/<component>/<version>/<NNNN-name>.patch

Examples:

    patches/gcc/14.2.0/0001-my-fix.patch
    patches/binutils/2.43/0001-my-fix.patch
    patches/musl/1.2.5/0001-my-fix.patch

Patches are applied in filename order, after crosstool-NG's own bundled patches.
The version directory must match the version selected in `toolconf`.
