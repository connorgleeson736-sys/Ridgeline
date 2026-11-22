//! Display feedback where the platform gives none to read (iOS, desktop tests): the
//! same interface as presentation.rs (Android's Vulkan display timing), reporting no
//! timing and never holding a frame back.
pub(crate) struct Presentation {
    pub actual: u64,
    pub input_to_display: u64,
    pub revision: u64,
    pub refresh: u64,
}
impl Presentation {
    pub fn new(_device: &wgpu::Device) -> Self {
        Self { actual: 0, input_to_display: 0, revision: 0, refresh: 0 }
    }
    /// Whether a new frame may be acquired: always.
    pub fn poll(&mut self, _surface: &wgpu::Surface<'_>) -> bool {
        true
    }
    pub fn submit(&mut self, _surface: &wgpu::Surface<'_>, revision: u64, _input: u64) {
        self.revision = revision;
    }
    pub fn pending(&self) -> u64 {
        0
    }
    pub fn available(&self) -> bool {
        false
    }
}
