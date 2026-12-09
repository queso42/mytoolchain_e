# citoolchain

CI builds a cross toolchain with crosstool-NG from `toolconf` (repo root)
and publishes it as the `citoolchain` artifact (`citoolchain.tar.xz` + `ct-ng.config`).

The Bootlin aarch64 musl toolchain is downloaded, relocated and put on `PATH`
so crosstool-NG can use it as the **host** compiler (Canadian cross).

## Your `toolconf`
Put a crosstool-NG config (full `.config` or `ct-ng savedefconfig` output) at the repo root.
For the Bootlin compiler to be used, set the host tuple to Bootlin's prefix, e.g.:

    CT_CANADIAN=y
    CT_HOST="aarch64-buildroot-linux-musl"

(check the exact prefix in `~/bootlin/bin` in the CI log; adjust if different).

Local: `cp toolconf .config && ct-ng olddefconfig && ct-ng build`.

## Patches
Drop patches in `patches/<component>/<version>/*.patch` (see `patches/README.md`).
CI sets `CT_LOCAL_PATCH_DIR` to this directory automatically (overriding any value in `toolconf`).


---
note: ai
