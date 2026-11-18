import CGtk
import Foundation

/// The `kittens` action: emoji kittens rain over the window for 5 seconds, as on the Mac. A drawing
/// area in the window's top overlay that takes no input, so clicks and keys go to what is below.
/// Nothing exists until the action runs, and everything is dropped when the rain ends.
final class Kittens {
    private struct Drop {
        var born: Double, x: Double, vx: Double, vy: Double, spin: Double, scale: Double, image: Int
    }

    private static let faces = ["🐱", "🐈", "😺", "😸", "😻", "🐈‍⬛"]
    /// Like the Mac's emitter cells: per face 2.5 a second, 200 ± 90 px/s down, ± 0.5 rad spread,
    /// 160 px/s² gravity, spin up to 2.5 rad/s, scale 0.9 ± 0.4, 7 s of life.
    private static let perSecond = 2.5 * Double(faces.count)
    private static let size = 72.0
    /// Pixels per point of the pre-drawn faces, so they stay sharp on a HiDPI screen.
    private static let density = 2.0

    private var area: Widget?
    private var overlay: Widget?
    private var images: [OpaquePointer] = []
    private var drops: [Drop] = []
    private var start = 0.0
    private var emitted = 0
    private var tick: guint = 0
    private var width = 0.0

    /// Starts the rain over `window`, whose child must be a GtkOverlay. False if it cannot.
    func show(over window: Widget) -> Bool {
        guard area == nil else { return true }
        guard let child = gtk_window_get_child(P(window)), isA(OpaquePointer(child), gtk_overlay_get_type()) else { return false }
        overlay = OpaquePointer(child)
        images = Kittens.faces.compactMap(Kittens.draw)
        let a = O(gtk_drawing_area_new())!
        area = a
        gtk_widget_set_can_target(P(a), 0)
        gtk_widget_set_can_focus(P(a), 0)
        gtk_widget_set_hexpand(P(a), 1)
        gtk_widget_set_vexpand(P(a), 1)
        let me = Unmanaged.passUnretained(self).toOpaque()
        gtk_drawing_area_set_draw_func(P(a), { _, cr, w, h, data in
            Unmanaged<Kittens>.fromOpaque(data!).takeUnretainedValue().paint(cr, Double(w), Double(h))
        }, me, nil)
        gtk_overlay_add_overlay(P(overlay), P(a))
        // Start as if it had been raining for a second, so the screen is not empty at first.
        start = Double(g_get_monotonic_time()) / 1e6 - 1
        emitted = 0
        drops = []
        tick = gtk_widget_add_tick_callback(P(a), { widget, _, data in
            let k = Unmanaged<Kittens>.fromOpaque(data!).takeUnretainedValue()
            return k.step() ? 1 : 0
        }, me, nil)
        return true
    }

    /// One frame: new drops, fading, the end. False stops the tick callback.
    private func step() -> Bool {
        guard let area else { return false }
        let now = Double(g_get_monotonic_time()) / 1e6 - start
        if now >= 6.4 { finish(); return false }
        if now > 6 { gtk_widget_set_opacity(P(area), max(0, (6.4 - now) / 0.4)) }
        if width <= 0 { width = Double(gtk_widget_get_width(P(area))) }
        while Double(emitted) / Kittens.perSecond <= now, !images.isEmpty {
            let speed = 200 + Double.random(in: -90...90), angle = Double.random(in: -0.5...0.5)
            drops.append(Drop(born: Double(emitted) / Kittens.perSecond, x: Double.random(in: 0...max(1, width)),
                              vx: speed * sin(angle), vy: speed * cos(angle), spin: Double.random(in: -2.5...2.5),
                              scale: 0.9 + Double.random(in: -0.4...0.4), image: emitted % images.count))
            emitted += 1
        }
        drops.removeAll { now - $0.born > 7 }
        gtk_widget_queue_draw(P(area))
        return true
    }

    private func paint(_ cr: OpaquePointer?, _ w: Double, _ h: Double) {
        guard let cr else { return }
        width = w
        let now = Double(g_get_monotonic_time()) / 1e6 - start
        let half = Kittens.size * Kittens.density / 2
        for d in drops {
            let t = now - d.born
            let y = -40 + d.vy * t + 80 * t * t
            guard y < h + Kittens.size else { continue }
            cairo_save(cr)
            cairo_translate(cr, d.x + d.vx * t, y)
            cairo_rotate(cr, d.spin * t)
            cairo_scale(cr, d.scale / Kittens.density, d.scale / Kittens.density)
            cairo_set_source_surface(cr, images[d.image], -half, -half)
            cairo_paint(cr)
            cairo_restore(cr)
        }
    }

    private func finish() {
        if let area, let overlay { gtk_overlay_remove_overlay(P(overlay), P(area)) }
        area = nil
        overlay = nil
        drops = []
        for i in images { cairo_surface_destroy(i) }
        images = []
    }

    /// A face drawn once into an image, at the screen's density.
    private static func draw(_ face: String) -> OpaquePointer? {
        let px = Int32(size * density)
        guard let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, px, px) else { return nil }
        let cr = cairo_create(surface)
        let layout = pango_cairo_create_layout(cr)
        let font = pango_font_description_new()
        pango_font_description_set_family(font, "sans")
        pango_font_description_set_absolute_size(font, 56 * density * 1024)  // PANGO_SCALE
        pango_layout_set_font_description(layout, font)
        pango_font_description_free(font)
        pango_layout_set_text(layout, face, -1)
        var w: Int32 = 0, h: Int32 = 0
        pango_layout_get_pixel_size(layout, &w, &h)
        cairo_move_to(cr, Double(px - w) / 2, Double(px - h) / 2)
        pango_cairo_show_layout(cr, layout)
        g_object_unref(raw(layout))
        cairo_destroy(cr)
        return surface
    }
}

/// Whether a GObject instance is of `type` or a subclass.
private func isA(_ object: OpaquePointer?, _ type: GType) -> Bool {
    guard let object else { return false }
    return UnsafeMutableRawPointer(object).withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
        g_type_check_instance_is_a($0, type) != 0
    }
}
