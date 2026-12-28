package launcher

import "lib:ipc"
import "lib:strings"
import "lib:system/settings"
import "lib:ui/theme"

// What the desktop does at a word, behind > or in the tab for it. Some are up to the window manager, which hears of
// them by our exit status, and some are lines in the file with the settings.

Command :: enum u32 {
	Theme_Dark,
	Theme_Light,
	Theme_Contrast,
	Bar_Top,
	Bar_Bottom,
	Wallpaper,
	Screenshot,
	Snip,
	Tour,
	Settings,
	Wifi,
	Setup,
	Lock,
	Reboot,
	Power_Off,
}

@(private = "file", rodata)
g_commands := [Command]struct {
	name, about: string,
	icon:        Icon,
	status:      string, // for the window manager. "": the settings do it
} {
	.Theme_Dark     = {"theme dark", "cool slate, for the evening", .Moon, ""},
	.Theme_Light    = {"theme light", "for a bright room", .Sun, ""},
	.Theme_Contrast = {"theme contrast", "bright text on black", .Contrast, ""},
	.Bar_Top        = {"bar top", "the bar at the top of the screen", .Bar_Top, ""},
	.Bar_Bottom     = {"bar bottom", "the bar at the bottom", .Bar_Bottom, ""},
	.Wallpaper      = {"wallpaper", "choose the picture behind the windows", .View, "wallpaper"},
	.Screenshot     = {"screenshot", "save a picture of the screen", .Camera, "screenshot"},
	.Snip           = {"snip", "save a part of the screen", .Crop, "snip"},
	.Tour           = {"tour", "let the raven show you around", .Guide, ""},
	.Settings       = {"settings", "all there is to choose", .Settings, "open settings"},
	.Wifi           = {"wifi", "join a wireless network", .Browse, "wifi"},
	.Setup          = {"setup", "Wi-Fi, and driving this machine from another", .Monitor, "setup"},
	.Lock           = {"lock", "nothing opens until you are back", .Lock, "lock"},
	.Reboot         = {"reboot", "start the machine again", .Restart, "restart"},
	.Power_Off      = {"poweroff", "switch the machine off", .Power, "poweroff"},
}

commands_add :: proc "contextless" () {
	for c, command in g_commands {
		item_add({tab = .Commands, number = u32(command), about = c.about, icon = c.icon}, c.name)
	}
}

// Ends the program unless it stays, to try another one, or says in g_wrong why it did not work.
command_do :: proc "contextless" (command: Command) {
	if status := g_commands[command].status; status != "" {
		if strings.starts_fold(status, "open ") {
			ipc.begins_tell()
		}
		ipc.status_set(status)
		ipc.exit()
	}
	s, error := settings_change(command)
	if error != .None {
		g_wrong = "There is no volume of yours to keep that on" if home() == nil else ipc.fs_error_text(error)
		return
	}
	if command == .Tour { // a raven that is there looks at the file itself
		ipc.status_set("" if s.guide.visible else "open guide")
		ipc.exit()
	}
	ipc.settings_saved()
}

@(private = "file")
settings_change :: proc "contextless" (command: Command) -> (s: settings.Settings, error: ipc.Fs_Error) {
	at := home()
	if at == nil {
		return s, .Not_Found
	}
	command := command
	return settings.change(&at.files, ipc.SETTINGS_FILE, proc "contextless" (s: ^settings.Settings, data: rawptr) {
		#partial switch (^Command)(data)^ {
		case .Theme_Dark:     s.theme = theme.Name.Dark
		case .Theme_Light:    s.theme = .Light
		case .Theme_Contrast: s.theme = .Contrast
		case .Bar_Top:        s.bar_bottom = false
		case .Bar_Bottom:     s.bar_bottom = true
		case .Tour:           s.guide.tour_done = false
		}
	}, &command, again = command == .Tour) // for `guide` the same file once more means the tour
}
