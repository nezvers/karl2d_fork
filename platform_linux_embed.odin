#+build linux
#+build !linux:android
package karl2d

import "platform_bindings/linux/glx"
import X "platform_bindings/linux/x11"

// ODIN_PLUG:
Gl_Binding :: struct {
	display: rawptr,
	drawable: uint,
	ctx: rawptr,
}

get_gl_binding :: proc() -> Gl_Binding {
	if glx.GetCurrentContext == nil {
		if _, ok := glx.load(); !ok {
			return {}
		}
	}

	return {
		display = rawptr(glx.GetCurrentDisplay()),
		drawable = uint(glx.GetCurrentDrawable()),
		ctx = rawptr(glx.GetCurrentContext()),
	}
}

set_gl_binding :: proc(binding: Gl_Binding) {
	if binding.ctx != nil {
		glx.MakeCurrent(auto_cast binding.display, glx.Drawable(binding.drawable), auto_cast binding.ctx)
	} else if glx.GetCurrentContext != nil && glx.GetCurrentContext() != nil {
		glx.MakeCurrent(glx.GetCurrentDisplay(), 0, nil)
	}
}

make_window_current :: proc() {
	window := (^X11_State)((^Linux_State)(get_internal_state().pf_state).win_state)

	when RENDER_BACKEND_NAME == "gl" {
		glue := (^Linux_GL_X11_Glue)(window.window_render_glue)
		glx.MakeCurrent(glue.display, glue.window, glue.gl_ctx)
	}
}

get_native_window :: proc() -> uintptr {
	window := (^X11_State)((^Linux_State)(get_internal_state().pf_state).win_state)
	return uintptr(window.window)
}

get_native_window_size :: proc(window: uintptr) -> (width: int, height: int, ok: bool) {
	if _, load_ok := X.load(); !load_ok {
		return
	}

	display := X.OpenDisplay(nil)

	if display == nil {
		return
	}

	defer X.CloseDisplay(display)
	attributes: X.XWindowAttributes

	if X.GetWindowAttributes(display, X.Window(window), &attributes) == X.Status(0) {
		return
	}

	return int(attributes.width), int(attributes.height), true
}
