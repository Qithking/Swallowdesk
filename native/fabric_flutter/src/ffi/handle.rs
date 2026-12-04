//! 句柄 RAII guard（批次 2：Drop 时经 FFI 释放，防泄漏）
//!
//! 释放函数按句柄类别分派（fabric.h 约定）：
//! - node → ffi_node_shutdown（shutdown 返回后回调不再触发）
//! - registry → ffi_registry_free
//! - session → ffi_session_close（"dropped" 理由；Drop 失败仅记录不 panic）
//! - 其余轻句柄（decoder / resume_store / block job / cast hub / sink / slot）→ ffi_handle_free
//!
//! 句柄 u64 单调递增不复用；释放后基座返回 FFI_ERR_BAD_HANDLE(-1)（悬垂即显错，无 UAF）。

use std::ffi::CString;

use super::{check, ffi_handle_free, ffi_node_shutdown, ffi_registry_free, ffi_session_close};

/// 轻句柄 guard（decoder / resume_store / block job / cast hub / sink / slot）
#[derive(Debug)]
pub struct LightHandle(u64);

impl LightHandle {
    /// 包装已成功创建的句柄（创建方在 check(rc) 通过后移交所有权）
    pub fn wrap(h: u64) -> Self {
        Self(h)
    }
    /// 裸值（传 FFI 入参；所有权仍在 guard，不释放）
    pub fn raw(&self) -> u64 {
        self.0
    }
}

impl Drop for LightHandle {
    fn drop(&mut self) {
        let _ = unsafe { ffi_handle_free(self.0) };
    }
}

/// 节点句柄 guard（Drop → ffi_node_shutdown：停事件泵 + 断言表回收）
#[derive(Debug)]
pub struct NodeHandle(u64);

impl NodeHandle {
    pub fn wrap(h: u64) -> Self {
        Self(h)
    }
    pub fn raw(&self) -> u64 {
        self.0
    }
    /// 显式停机（检查返回码；Drop 兜底幂等释放——shutdown 后句柄已清表，重释返回 BAD_HANDLE 忽略）
    pub fn shutdown(&self) -> anyhow::Result<()> {
        check(unsafe { ffi_node_shutdown(self.0) }, "ffi_node_shutdown")
    }
}

impl Drop for NodeHandle {
    fn drop(&mut self) {
        let _ = unsafe { ffi_node_shutdown(self.0) };
    }
}

/// 注册表句柄 guard（Drop → ffi_registry_free）
#[derive(Debug)]
pub struct RegistryHandle(u64);

impl RegistryHandle {
    pub fn wrap(h: u64) -> Self {
        Self(h)
    }
    pub fn raw(&self) -> u64 {
        self.0
    }
}

impl Drop for RegistryHandle {
    fn drop(&mut self) {
        let _ = unsafe { ffi_registry_free(self.0) };
    }
}

/// 会话句柄 guard（Drop → ffi_session_close("dropped")）
#[derive(Debug)]
pub struct SessionHandle(u64);

impl SessionHandle {
    pub fn wrap(h: u64) -> Self {
        Self(h)
    }
    pub fn raw(&self) -> u64 {
        self.0
    }
    /// 显式关闭（带自定义理由；Drop 兜底重释返回 BAD_HANDLE 忽略）
    pub fn close(&self, reason: &str) -> anyhow::Result<()> {
        let r = CString::new(reason).map_err(|_| anyhow::anyhow!("理由含 NUL"))?;
        check(unsafe { ffi_session_close(self.0, r.as_ptr()) }, "ffi_session_close")
    }
}

impl Drop for SessionHandle {
    fn drop(&mut self) {
        let r = CString::new("dropped").expect("固定理由无 NUL");
        let _ = unsafe { ffi_session_close(self.0, r.as_ptr()) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ffi::{check, ffi_decoder_new};

    /// 轻句柄：wrap → raw 可用 → Drop 释放（重释 BAD_HANDLE 证已清表）
    #[test]
    fn light_guard_frees_on_drop() {
        let mut h = 0u64;
        check(unsafe { ffi_decoder_new(&mut h) }, "ffi_decoder_new").expect("decoder 创建");
        let g = LightHandle::wrap(h);
        assert_eq!(g.raw(), h);
        drop(g);
        // 已释放句柄再 free = BAD_HANDLE(-1)（证 Drop 确实释放了）
        assert_eq!(unsafe { ffi_handle_free(h) }, -1, "Drop 后应已清表");
    }

    /// 双重释放防护：显式 shutdown 后 Drop 兜底不 panic（幂等清表）
    #[test]
    fn double_free_is_safe() {
        let mut h = 0u64;
        check(unsafe { ffi_decoder_new(&mut h) }, "ffi_decoder_new").expect("decoder 创建");
        let g = LightHandle::wrap(h);
        assert_eq!(unsafe { ffi_handle_free(h) }, 0, "显式释放");
        drop(g); // 兜底再释 = BAD_HANDLE，静默忽略，不 panic
    }
}
