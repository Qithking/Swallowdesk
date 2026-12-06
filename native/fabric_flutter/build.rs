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
        // 基座 dylib install_name 为 @rpath 口径（基座执行文档 163 条）：Rust 静态链接
        // .a 时依赖闭包仍会把 dylib 的 install_name 写进产物 LC_LOAD_DYLIB，
        // 运行时 dyld 按 @rpath 解析——此处注册 FFI 目录为 rpath 路径之一；
        // app 打包时 dylib 随 bundle 进 Frameworks/，由打包配置补 @executable_path/../Frameworks。
        println!("cargo:rustc-link-arg=-Wl,-rpath,{}", dir.display());
    }
    // Windows(gnu) 静态链接基座 .a：内嵌的 getrandom/serialport .o 引用系统库符号
    // （BCryptGenRandom/SystemFunction036 → bcrypt/advapi32；SetupDi* → setupapi；
    // CM_Get_* → cfgmgr32）。这两个 crate 的构建脚本不在上层依赖树里运行，
    // 链接指令不会自动传递，必须显式补库（执行文档 168 条 CI 实测修复）
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        println!("cargo:rustc-link-lib=bcrypt");
        println!("cargo:rustc-link-lib=advapi32");
        println!("cargo:rustc-link-lib=setupapi");
        println!("cargo:rustc-link-lib=cfgmgr32");
    }
    println!("cargo:rerun-if-env-changed=FABRIC_FFI_DIR");
    println!("cargo:rerun-if-changed={}", lib.display());
}
