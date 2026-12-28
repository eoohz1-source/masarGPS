//! أخطاء مفهومة للواجهة: كل رقم يقابله شرح وحل بالعربي داخل التطبيق.

use idevice::IdeviceError;

pub const BAD_PAIRING_FILE: i32 = 1;
pub const UNREACHABLE: i32 = 2;
pub const PAIRING_REJECTED: i32 = 3;
pub const NEEDS_PERSONALIZED_IMAGE: i32 = 4;
pub const NEEDS_CRYPTEX_IMAGE: i32 = 5;
pub const DEVELOPER_MODE_OFF: i32 = 6;
pub const SERVICE_FAILED: i32 = 7;
pub const CANCELLED: i32 = 8;
pub const INVALID_INPUT: i32 = 9;
pub const MOUNT_FAILED: i32 = 10;

#[derive(Debug, Clone, PartialEq)]
pub struct CoreError {
    pub code: i32,
    pub message: String,
}

impl CoreError {
    pub fn new(code: i32, message: impl Into<String>) -> Self {
        Self { code, message: message.into() }
    }

    pub fn device(code: i32, context: &str, e: IdeviceError) -> Self {
        let code = match e {
            IdeviceError::DeveloperModeNotEnabled => DEVELOPER_MODE_OFF,
            _ => code,
        };
        Self::new(code, format!("{context}: {e}"))
    }

    /// إعادة المحاولة ما تفيد هنا، لازم تدخل من المستخدم.
    pub fn needs_user(&self) -> bool {
        matches!(
            self.code,
            BAD_PAIRING_FILE
                | PAIRING_REJECTED
                | NEEDS_PERSONALIZED_IMAGE
                | NEEDS_CRYPTEX_IMAGE
                | DEVELOPER_MODE_OFF
                | INVALID_INPUT
        )
    }
}
