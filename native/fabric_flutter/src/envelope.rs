//! 会话信封编解码（chat/rc/clip 共用 DATA payload 线上格式）。
//!
//! 格式（PF v1.6 §8.7.1）：`[len u32 LE][JSON UTF-8]`，len = 后续 JSON 字节数，
//! 解码侧严格自校验（len 与实际不符即违规，由调用方按各自协议处置）。
//! 2026-12-08 审查聚合：原先三处同形编解码收拢一处，语义不变。

/// 编码信封 payload：`[len u32 LE][JSON body]`
pub(crate) fn encode(body: &str) -> Vec<u8> {
    let mut payload = Vec::with_capacity(4 + body.len());
    payload.extend_from_slice(&(body.len() as u32).to_le_bytes());
    payload.extend_from_slice(body.as_bytes());
    payload
}

/// 信封头解析 + JSON 反序列化。
/// Err 携带违规细节（rc 治理面直接上抛；chat/clip 忽略细节按违规处理）。
pub(crate) fn parse_json(payload: &[u8]) -> Result<serde_json::Value, String> {
    if payload.len() < 4 {
        return Err("payload 短于 4 字节头".into());
    }
    let len = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]) as usize;
    if len != payload.len() - 4 {
        return Err(format!("长度字段 {len} 与实际不符（实际 {}）", payload.len() - 4));
    }
    serde_json::from_slice(&payload[4..]).map_err(|e| format!("JSON 解析失败: {e}"))
}
