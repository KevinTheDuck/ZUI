//! weft: a GPU-accelerated, declarative UI library for Zig.
//!
//! Status: design stage. See docs/architecture.md. Only the dependency-free foundations below
//! exist so far; the rest of the module map is listed so the layout of the library is visible
//! from its root.
//!
//!   platform   windows, input, IME, clipboard, dialogs        (SDL3 backend first)
//!   gpu        SDL_GPU renderer: Vulkan, Metal, D3D12          (scene -> draw calls)
//!   text       FreeType + HarfBuzz shaping, glyph atlas, line layout cache
//!   scene      paint primitives: quads, shadows, glyphs, paths, images, blur, layers
//!   layout     CSS flexbox, grid subset, absolute positioning, text measurement
//!   style      typed CSS-like styles, tokens, state variants, cascade
//!   anim       transitions, keyframes, presence (enter/leave), springs, frame scheduling
//!   reactive   signals, derived values, views, auto-tracked re-render
//!   app        App, Window, contexts, actions and keymaps, focus, executors
//!   kit        components: button, input, select, modal, toast, scroll view, split pane, ...
//!   rich       markdown view, code view, SVG image, selection areas
//!   editor     code editor: rope, tree-sitter highlighting, vim mode

pub const easing = @import("easing.zig");
pub const color = @import("color.zig");

pub const Easing = easing.Easing;
pub const Color = color.Color;

test {
    @import("std").testing.refAllDecls(@This());
}
