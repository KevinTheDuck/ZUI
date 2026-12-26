//! What a device is asked for, as the backends take it.

const builtin = @import("builtin");

pub const Error = error{ GpuDevice, ClaimWindow, Shader, Pipeline, Buffer, Texture, Frame, OutOfMemory };

/// Which GPU draws on a machine with two.
pub const Gpu = enum {
    /// The one the desktop draws with: frames reach the screen without a copy between GPUs,
    /// and a compositor that cannot read another GPU's images still shows them. On Linux, Mesa's
    /// device-select layer says which; without it, the discrete one.
    auto,
    /// The integrated one: a discrete GPU stays asleep. Windows may show nothing where the
    /// desktop draws with the other GPU and cannot read this one's images.
    low_power,
    /// The discrete one, for apps whose scenes need it.
    high_performance,
};

pub const Options = struct {
    gpu: Gpu = .auto,
    /// Enable SDL GPU assertions and backend validation layers (Vulkan validation, D3D12 debug
    /// layer, Metal validation). Defaults to true in debug builds.
    debug: bool = builtin.mode == .debug,
};
