// Bản Node của cầu nối HarmonyOS, chỉ để kiểm thử: cùng mã nguồn harmony/native/src/lib.rs, đổi napi-ohos sang napi-rs.
extern crate napi as napi_ohos;

#[path = "../../../native/src/lib.rs"]
mod bridge;
