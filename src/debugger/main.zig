const std = @import("std");
const zglfw = @import("zglfw");
const zgpu = @import("zgpu");
const zgui = @import("zgui");
const wgpu = zgpu.wgpu;
const app = @import("app.zig");

pub fn main(init: std.process.Init) !void {
    try runUi(init, app.init, app.update, app.deinit);
}

fn updateState() bool {
    zgui.text("Hello world!", .{});
    zgui.separator();
    zgui.textDisabled("Drag the separators between panes to resize them.", .{});
    return false;
}

fn runUi(init: std.process.Init, init_fn: fn (std.process.Init) void, update_fn: fn () bool, deinit_fn: fn () void) !void {
    const gpa = init.gpa;

    try zglfw.init();
    defer zglfw.terminate();

    zglfw.windowHint(.client_api, .no_api);

    const window = try zglfw.Window.create(1280, 720, "cc2 debugger", null, null);
    defer window.destroy();
    window.setSizeLimits(400, 300, -1, -1);

    const gctx = try zgpu.GraphicsContext.create(
        gpa,
        .{
            .window = window,
            .fn_getTime = @ptrCast(&zglfw.getTime),
            .fn_getFramebufferSize = @ptrCast(&zglfw.Window.getFramebufferSize),
            .fn_getWin32Window = @ptrCast(&zglfw.getWin32Window),
            .fn_getX11Display = @ptrCast(&zglfw.getX11Display),
            .fn_getX11Window = @ptrCast(&zglfw.getX11Window),
            .fn_getWaylandDisplay = @ptrCast(&zglfw.getWaylandDisplay),
            .fn_getWaylandSurface = @ptrCast(&zglfw.getWaylandWindow),
            .fn_getCocoaWindow = @ptrCast(&zglfw.getCocoaWindow),
        },
        .{},
    );
    defer gctx.destroy(gpa);

    zgui.init(gpa);
    defer zgui.deinit();

    zgui.io.setConfigFlags(.{ .dock_enable = true });

    _ = zgui.io.addFontFromMemory(@embedFile("fonts/JBMono.ttf"), 30.0);

    zgui.backend.init(
        window,
        gctx.device,
        @backingInt(zgpu.GraphicsContext.swapchain_format),
        @backingInt(wgpu.TextureFormat.undef),
    );
    defer zgui.backend.deinit();

    const scale = window.getContentScale();
    zgui.getStyle().scaleAllSizes(@max(scale[0], scale[1]));

    var first_frame = true;

    while (!window.shouldClose()) {
        zglfw.pollEvents();

        zgui.backend.newFrame(
            gctx.swapchain_descriptor.width,
            gctx.swapchain_descriptor.height,
        );

        if (first_frame) {
            init_fn(init);
            first_frame = false;
        }

        if (update_fn())
            break;

        const swapchain_texv = gctx.swapchain.getCurrentTextureView();
        defer swapchain_texv.release();

        const commands = commands: {
            const encoder = gctx.device.createCommandEncoder(null);
            defer encoder.release();

            {
                const pass = zgpu.beginRenderPassSimple(
                    encoder,
                    .load,
                    swapchain_texv,
                    null,
                    null,
                    null,
                );
                defer zgpu.endReleasePass(pass);

                zgui.backend.draw(pass);
            }

            break :commands encoder.finish(null);
        };
        defer commands.release();

        gctx.submit(&.{commands});
        _ = gctx.present();
    }

    deinit_fn();
}
