//! 批次 2：基座 FFI 静态链接（FR-BIND-08 二进制消费口径）
//!
//! 查找顺序：FABRIC_FFI_DIR env（CI 显式 pin）→ vendor/（scripts/build_fabric_ffi.sh 拷入）。
//! 静态库缺失时 fail-fast，给出修复指引（与旧 fabric path 依赖并存期，链接双份基座编译产物
//! 依赖 Rust 符号含编译期 metadata 哈希不冲突——spike 已验证）。
use std::path::PathBuf;

fn main() {
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR 缺失"));
    let dir = std::env::var("FABRIC_FFI_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| manifest.join("vendor"));
    let lib = dir.join("libfabric_ffi.a");
    assert!(
        lib.exists(),
        "未找到基座 FFI 静态库 {}（先运行 scripts/build_fabric_ffi.sh，或设置 FABRIC_FFI_DIR 指向含 libfabric_ffi.a 的目录）",
        lib.display()
    );
    println!("cargo:rustc-link-search=native={}", dir.display());
    println!("cargo:rustc-link-lib=static=fabric_ffi");
    // 基座 if-watch（Apple 网络监视）编译产物引用 SystemConfiguration/CoreFoundation，
    // 链接最终二进制（测试/应用）需显式补 framework 标志（cargo test 首次暴露）
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        println!("cargo:rustc-link-lib=framework=SystemConfiguration");
        println!("cargo:rustc-link-lib=framework=CoreFoundation");
    }
    println!("cargo:rerun-if-env-changed=FABRIC_FFI_DIR");
    println!("cargo:rerun-if-changed={}", lib.display());
}
