//! rinj —— rc 输入注入器抽象（Rust 内部模块，非 Dart 面）。
//!
//! 独立于 rc.rs 的原因：frb codegen 对 rust_input 模块内的 trait 自动生成
//! Dart 桥接（无视可见性），连带实现类型（EnigoInjector/FailInjector）与
//! 动作模型（RcAction）全部进 frb_generated.rs 导致编译失败；本模块不在
//! rust_input 扫描范围，彻底隔离（用户决议 2026-12-03）。

use std::sync::Mutex;

/// 注入动作（平台无关；坐标为绝对像素，mock 断言粒度）
#[derive(Debug, Clone, PartialEq)]
pub enum RcAction {
    /// 绝对坐标移动
    MouseMoveAbs { x: i32, y: i32 },
    /// 按下（b：0 左 / 1 右 / 2 中）
    ButtonDown { b: u8 },
    /// 释放
    ButtonUp { b: u8 },
    /// 滚轮
    Scroll { dy: i32 },
    /// 按键按下（ch/hid 至少其一）
    KeyDown { ch: Option<char>, hid: Option<u32> },
    /// 按键释放
    KeyUp { ch: Option<char>, hid: Option<u32> },
    /// 媒体键（code 白名单 1~8 由 rc.rs parse 层校验；enigo Media 映射见 media_key）
    MediaKey { code: u8 },
}

/// USB HID 键盘 usage → enigo Key（键盘页 0x07；仅 v1 常用键集，缺失键报 RC-004）
/// Option 全平台可用（enigo 语义：macOS Option / Linux+Windows Alt）
pub fn hid_to_key(hid: u32) -> Option<enigo::Key> {
    use enigo::Key as K;
    Some(match hid {
        0x0028 => K::Return,
        0x0029 => K::Escape,
        0x002A => K::Backspace,
        0x002B => K::Tab,
        0x002C => K::Space,
        0x003A => K::F1,
        0x003B => K::F2,
        0x003C => K::F3,
        0x003D => K::F4,
        0x003E => K::F5,
        0x003F => K::F6,
        0x0040 => K::F7,
        0x0041 => K::F8,
        0x0042 => K::F9,
        0x0043 => K::F10,
        0x0044 => K::F11,
        0x0045 => K::F12,
        0x004A => K::Home,
        0x004B => K::PageUp,
        0x004C => K::Delete,
        0x004D => K::End,
        0x004E => K::PageDown,
        0x004F => K::RightArrow,
        0x0050 => K::LeftArrow,
        0x0051 => K::DownArrow,
        0x0052 => K::UpArrow,
        0x00E0 | 0x00E4 => K::Control,
        0x00E1 | 0x00E5 => K::Shift,
        0x00E2 | 0x00E6 => K::Option,
        0x00E3 | 0x00E7 => K::Meta,
        _ => return None,
    })
}

fn button_of(b: u8) -> anyhow::Result<enigo::Button> {
    Ok(match b {
        0 => enigo::Button::Left,
        1 => enigo::Button::Right,
        2 => enigo::Button::Middle,
        _ => anyhow::bail!("未知按钮 {b}"),
    })
}

fn key_of(ch: Option<char>, hid: Option<u32>) -> anyhow::Result<enigo::Key> {
    if let Some(c) = ch {
        return Ok(enigo::Key::Unicode(c));
    }
    let hid = hid.expect("kd/ku 校验已保证 ch/hid 至少其一");
    hid_to_key(hid).ok_or_else(|| anyhow::anyhow!("未支持的按键 hid=0x{hid:04X}"))
}

/// 媒体键 code 白名单映射（PF v2.0 §8.7.5：1=播放/暂停 2=下一曲 3=上一曲
/// 4=音量+ 5=音量- 6=静音 7=亮度+ 8=亮度-；亮度键仅 macOS 支持，
/// 其他平台按注入失败 RC-004 既有链路计）
fn media_key(code: u8) -> anyhow::Result<enigo::Key> {
    use enigo::Key as K;
    Ok(match code {
        1 => K::MediaPlayPause,
        2 => K::MediaNextTrack,
        3 => K::MediaPrevTrack,
        4 => K::VolumeUp,
        5 => K::VolumeDown,
        6 => K::VolumeMute,
        #[cfg(target_os = "macos")]
        7 => K::BrightnessUp,
        #[cfg(target_os = "macos")]
        8 => K::BrightnessDown,
        _ => anyhow::bail!("平台不支持媒体键 code={code}"),
    })
}

/// 输入注入器抽象（测试 mock 断言动作序列；生产 enigo）
pub trait InputInjector: Send + Sync {
    /// 注入坐标系全幅（xcap 主显宽高：三平台与 enigo Abs 坐标系同口径，
    /// macOS = CGDisplayBounds 逻辑点 = CGEvent 坐标系）
    fn display_size(&self) -> anyhow::Result<(f64, f64)>;
    /// 执行单条动作；Err 文案上抛 InjectError（RC-004）
    fn perform(&self, action: &RcAction) -> anyhow::Result<()>;
}

/// enigo 真实注入器（桌面三平台；Enigo 非线程安全，Mutex 收口）
pub struct EnigoInjector {
    enigo: Mutex<enigo::Enigo>,
}

impl EnigoInjector {
    pub fn new() -> anyhow::Result<Self> {
        let enigo = enigo::Enigo::new(&enigo::Settings::default())
            .map_err(|e| anyhow::anyhow!("RC-004 {}", new_con_err_text(&e)))?;
        Ok(Self { enigo: Mutex::new(enigo) })
    }
}

/// 构造错误 → 引导文案（macOS TCC 辅助功能授权在 Enigo 构造期即检查——enigo 0.6.1
/// NewConError::NoPermission；注入期 InputError 无权限变体）
fn new_con_err_text(e: &enigo::NewConError) -> String {
    match e {
        enigo::NewConError::NoPermission => {
            "缺少辅助功能权限：请在 系统设置 > 隐私与安全性 > 辅助功能 中授权本应用后重试".into()
        }
        _ => e.to_string(),
    }
}

impl InputInjector for EnigoInjector {
    fn display_size(&self) -> anyhow::Result<(f64, f64)> {
        let mut mons =
            xcap::Monitor::all().map_err(|e| anyhow::anyhow!("RC-004 显示器枚举失败: {e}"))?;
        let mon = match mons.iter().position(|m| m.is_primary().unwrap_or(false)) {
            Some(i) => mons.swap_remove(i),
            None => mons.pop().ok_or_else(|| anyhow::anyhow!("RC-004 无可用显示器"))?,
        };
        Ok((mon.width()? as f64, mon.height()? as f64))
    }

    fn perform(&self, action: &RcAction) -> anyhow::Result<()> {
        // 锁住整个动作执行（Enigo 非线程安全）；单动作微秒级，无并发放大
        let mut eg = self.enigo.lock().unwrap();
        use enigo::{Axis, Coordinate, Direction, Keyboard, Mouse};
        let r = match action {
            RcAction::MouseMoveAbs { x, y } => eg.move_mouse(*x, *y, Coordinate::Abs),
            RcAction::ButtonDown { b } => eg.button(button_of(*b)?, Direction::Press),
            RcAction::ButtonUp { b } => eg.button(button_of(*b)?, Direction::Release),
            RcAction::Scroll { dy } => eg.scroll(*dy, Axis::Vertical),
            RcAction::KeyDown { ch, hid } => eg.key(key_of(*ch, *hid)?, Direction::Press),
            RcAction::KeyUp { ch, hid } => eg.key(key_of(*ch, *hid)?, Direction::Release),
            // 媒体键瞬时动作（按下即释放）
            RcAction::MediaKey { code } => eg.key(media_key(*code)?, Direction::Click),
        };
        r.map_err(|e| anyhow::anyhow!("RC-004 注入失败: {e}"))
    }
}

/// 构造失败降级注入器（如 macOS 无辅助功能权限，用户决议 2026-12-03）：
/// 不阻断 init，会话仍可建立；所有注入报 RC-004 + 构造期引导文案，连续失败断会话
pub struct FailInjector(pub(crate) String);

impl InputInjector for FailInjector {
    fn display_size(&self) -> anyhow::Result<(f64, f64)> {
        anyhow::bail!("{}", self.0)
    }
    fn perform(&self, _action: &RcAction) -> anyhow::Result<()> {
        anyhow::bail!("{}", self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_of_prefers_ch_over_hid() {
        assert_eq!(key_of(Some('z'), Some(0x9999)).unwrap(), enigo::Key::Unicode('z'));
        assert_eq!(key_of(None, Some(0x0028)).unwrap(), enigo::Key::Return);
        assert!(key_of(None, Some(0x9999)).is_err()); // 未支持按键 → RC-004
    }

    #[test]
    fn hid_to_key_core_keys() {
        assert_eq!(hid_to_key(0x0028), Some(enigo::Key::Return));
        assert_eq!(hid_to_key(0x002C), Some(enigo::Key::Space));
        assert_eq!(hid_to_key(0x0052), Some(enigo::Key::UpArrow));
        assert_eq!(hid_to_key(0x00E3), Some(enigo::Key::Meta));
        assert_eq!(hid_to_key(0x9999), None);
    }

    #[test]
    fn media_key_whitelist_mapping() {
        use enigo::Key as K;
        assert_eq!(media_key(1).unwrap(), K::MediaPlayPause);
        assert_eq!(media_key(2).unwrap(), K::MediaNextTrack);
        assert_eq!(media_key(3).unwrap(), K::MediaPrevTrack);
        assert_eq!(media_key(4).unwrap(), K::VolumeUp);
        assert_eq!(media_key(5).unwrap(), K::VolumeDown);
        assert_eq!(media_key(6).unwrap(), K::VolumeMute);
        // 亮度键仅 macOS 编入（PF v2.0 §8.7.5：平台不支持 → RC-004 注入失败链路）
        #[cfg(target_os = "macos")]
        {
            assert_eq!(media_key(7).unwrap(), K::BrightnessUp);
            assert_eq!(media_key(8).unwrap(), K::BrightnessDown);
        }
        assert!(media_key(0).is_err());
        assert!(media_key(9).is_err());
    }
}
