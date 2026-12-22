-- The format dropdown shared by the downloads page and the plugin's settings card. It is a light
-- overlay, so the shell draws a full-window layer under it: a press outside the panel, Escape and
-- any other message close it, and choosing an option sends its message and closes behind it.
local wonderland = require("wonderland")
local ui = require("beat-ui")

local div, text, sty = wonderland.div, wonderland.text, wonderland.sty

---@class beat.ytdl.FormatMenuModule: beat.OverlaySurface
---@field names table<string, string>
local surface = { light = true }

---@type table<string, string>
surface.names = { webm = "Opus (.opus)", m4a = "AAC (m4a)" }

---@type { value: "webm"|"m4a", label: string }[]
local CHOICES = {
	{ value = "m4a", label = "AAC (m4a)" },
	{ value = "webm", label = "Opus (.opus)" }
}

local DISMISS = { type = "dismiss" }
local KEEP = { type = "keep" }

---@class beat.ytdl.FormatMenuState: beat.OverlayState
---@field format "webm"|"m4a"
---@field target "page"|"settings"
---@field plugin string
---@field x number?
---@field y number?
---@field width number?

---@param app beat.App
---@param params beat.OverlayParams
---@return beat.ytdl.FormatMenuState
function surface.new(app, params)
	local formatValue = params.format == "webm" and "webm" or "m4a"
	local target = params.target == "settings" and "settings" or "page"
	local plugin = type(params.plugin) == "string" and params.plugin or "ytdl"
	local x = type(params.x) == "number" and params.x or nil
	local y = type(params.y) == "number" and params.y or nil
	local width = type(params.width) == "number" and params.width or nil
	local buttonHeight = type(params.buttonHeight) == "number" and params.buttonHeight or nil
	if x == nil or y == nil then
		-- A card control does not know where the page laid it out, so the click's pointer places
		-- the menu: its x is already anchored in the card, and its y is the pressed row plus the
		-- button's height, leaving the menu just below the control.
		local pointer = app.layoutPlugin ~= nil and app.window ~= nil and app.layoutPlugin:pointer(app.window) or nil
		if pointer ~= nil then
			local theme = app.services.appearance.theme
			local height = buttonHeight or theme:px(34)
			if x == nil then x = pointer.x end
			if y == nil then y = pointer.y + height / 2 + theme:px(4) end
		end
	end
	return {
		format = formatValue,
		target = target,
		plugin = plugin,
		x = x,
		y = y,
		width = width
	}
end

---@param option { value: "webm"|"m4a", label: string }
---@param state beat.ytdl.FormatMenuState
---@return beat.AnyMessage
local function choiceMessage(option, state)
	if state.target == "settings" then
		return { type = "pluginSetting", plugin = state.plugin, key = "format", value = option.value }
	end
	if option.value == "webm" then
		return { type = "ytdl:format", custom = true, format = "webm" }
	end
	return { type = "ytdl:format", custom = true, format = "m4a" }
end

--- A second press of the format button while the menu is open closes it rather than opening
--- another menu over it.
---@param app beat.App
---@param overlay beat.OverlayInstance
---@param message beat.AnyMessage
---@return boolean?
function surface.update(app, overlay, message)
	if message.type == "ytdl:toggleFormat" then
		app:close(overlay)
		return true
	end
	return false
end

---@param app beat.App
---@param overlay beat.OverlayInstance
---@param window wonderland.RenderWindow
---@return wonderland.Element
function surface.view(app, overlay, window)
	local state = overlay.state --[[@as beat.ytdl.FormatMenuState]]
	local theme = app.services.appearance.theme
	local ctx = app:ui(window)
	local width = state.width or theme:px(160)
	local rowHeight = theme:px(34)
	local padding = theme:px(8)
	local gap = theme:px(2)
	local count = #CHOICES
	local height = padding * 2 + count * rowHeight + (count - 1) * gap
	local margin = theme:px(8)
	local x = math.max(margin, math.min(state.x or margin, window.width - width - margin))
	local y = math.max(margin, math.min(state.y or margin, window.height - height - margin))

	local rowWidth = width - padding * 2
	local rowPad = theme:px(10)
	local checkSize = theme:px(15)
	local labelWidth = rowWidth - rowPad * 2 - checkSize - theme:px(8)
	local rows = {}
	for _, option in ipairs(CHOICES) do
		local selected = state.format == option.value
		local base = sty()
			:row():w(rowWidth):h(rowHeight):pad(0, rowPad, 0, rowPad):gap(theme:px(8)):align("center")
			:justify("space-between"):radius(theme:radius("sm"))
		local hover = sty()
			:row():w(rowWidth):h(rowHeight):pad(0, rowPad, 0, rowPad):gap(theme:px(8)):align("center")
			:justify("space-between"):radius(theme:radius("sm"))
		if selected then base:bg(theme:color("accent")) end
		hover:bg(selected and theme:color("accent") or theme:color("hover"))
		local labelStyle = theme:s():w(labelWidth):text(theme:type("sm")):weight("medium"):ellipsis()
		labelStyle:fg(selected and theme.accentInk or theme:color("text"))
		local trailing = selected and ui.icon(ctx, {
			name = "check",
			size = checkSize,
			colour = theme.accentInk
		}) or div():style(sty():size(checkSize, checkSize))
		rows[#rows + 1] = div()
			:style(base):hover(hover):onClick(choiceMessage(option, state))
			:children({ text(option.label):style(labelStyle), trailing })
	end

	local panel = div()
		:style(
			sty()
				:w(width):h(height):column():pad(padding - theme:px(2)):gap(gap):radius(theme:radius("md"))
				:bg(theme:color("elevated")):border(theme:px(2), theme:color("border"))
				:shadow(0, theme:px(12), theme:px(32), "#00000080")
		):onClick(KEEP):children(rows)

	return div()
		:style(sty():fill():offset(0, 0):z(120))
		:blockPointer():onClick(DISMISS)
		:children({ div():style(sty():w(width):h(height):offset(x, y)):children({ panel }) })
end

return surface
