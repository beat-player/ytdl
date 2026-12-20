-- The plugin's settings card on the Plugins page: where downloads go inside the music folder and
-- the format a new download starts with. The card is given only a theme and a width (not the
-- window's UI context), so it builds its rows from wonderland directly, the way beat's own
-- settings cards do.
local wonderland = require("wonderland")

local div, text, sty = wonderland.div, wonderland.text, wonderland.sty

---@type beat.PluginSettingMessage
local SET_OPUS = { type = "pluginSetting", plugin = "ytdl", key = "format", value = "webm" }
---@type beat.PluginSettingMessage
local SET_AAC = { type = "pluginSetting", plugin = "ytdl", key = "format", value = "m4a" }

---@param value string
---@return beat.PluginSettingMessage
local function typedSubfolder(value)
	return { type = "pluginSetting", plugin = "ytdl", key = "subfolder", value = value }
end

---@return nil
local function submitSubfolder() return nil end

local ROW_HEIGHT = 34
local BUTTON_HEIGHT = 32
local COPY_HEIGHT = 14
local GAP = 8

---@class beat.ytdl.SettingsStyles
---@field column wonderland.StyleBuilder
---@field row wonderland.StyleBuilder
---@field label wonderland.StyleBuilder
---@field field wonderland.StyleBuilder
---@field fieldText wonderland.StyleBuilder
---@field primary wonderland.StyleBuilder
---@field secondary wonderland.StyleBuilder
---@field primaryLabel wonderland.StyleBuilder
---@field secondaryLabel wonderland.StyleBuilder
---@field copy wonderland.StyleBuilder

---@type table<beat.Theme, table<number, beat.ytdl.SettingsStyles>>
local styleCache = setmetatable({}, { __mode = "k" })

---@param theme beat.Theme
---@param width number
---@return beat.ytdl.SettingsStyles
local function stylesFor(theme, width)
	local byWidth = styleCache[theme]
	if byWidth == nil then
		byWidth = {}
		styleCache[theme] = byWidth
	end
	local found = byWidth[width]
	if found ~= nil then return found end

	local labelWidth = theme:px(104)
	local gap = theme:px(10)
	local buttonWidth = math.max(theme:px(84), math.min(theme:px(126), math.floor((width - labelWidth - gap * 3) / 2)))
	local fieldWidth = math.max(theme:px(80), width - labelWidth - gap)
	local radius = theme:radius("sm")
	---@param primary boolean
	---@return wonderland.StyleBuilder
	local function buttonStyle(primary)
		local style = sty():h(theme:px(BUTTON_HEIGHT)):w(buttonWidth):row():align("center"):justify("center"):radius(radius)
		if primary then
			style:bg(theme:color("accent"))
		else
			style:bg(theme:color("hover")):border(theme:px(1), theme:color("border"))
		end
		return style
	end
	---@type beat.ytdl.SettingsStyles
	local styles = {
		column = sty():w(width):column():gap(theme:space(GAP)),
		row = sty():row():w(width):h(theme:px(ROW_HEIGHT)):gap(gap):align("center"),
		label = theme:s():w(labelWidth):text(theme:type("sm")):fg(theme:color("muted")),
		field = sty()
			:w(fieldWidth):h(theme:px(ROW_HEIGHT)):row():align("center")
			:pad(0, theme:px(10), 0, theme:px(10)):radius(radius):bg(theme:color("bg"))
			:border(theme:px(1), theme:color("border")),
		fieldText = theme:s():wrel(1.0):text(theme:type("sm")):fg(theme:color("text")):ellipsis(),
		primary = buttonStyle(true),
		secondary = buttonStyle(false),
		primaryLabel = theme:s():text(theme:type("sm")):weight("semibold"):fg(theme.accentInk),
		secondaryLabel = theme:s():text(theme:type("sm")):weight("semibold"):fg(theme:color("text")),
		copy = theme:s():w(width):h(theme:px(COPY_HEIGHT)):text(theme:type("xs")):fg(theme:color("faint")):ellipsis()
	}
	byWidth[width] = styles
	return styles
end

---@param styles beat.ytdl.SettingsStyles
---@param selected boolean
---@param label string
---@param message beat.PluginSettingMessage
---@return wonderland.Element
local function formatButton(styles, selected, label, message)
	local button = div():style(selected and styles.primary or styles.secondary):onClick(message)
	return button:children(text(label):style(selected and styles.primaryLabel or styles.secondaryLabel))
end

---@type beat.PluginSettingsDefinition
local settings = {
	title = "YouTube downloads",
	defaults = { subfolder = "YouTube", format = "m4a" },
	---@param app beat.App
	---@param ctx beat.PluginSettingsContext
	---@return wonderland.Element
	view = function(app, ctx)
		local theme = app.services.appearance.theme
		local styles = stylesFor(theme, ctx.width)
		local values = ctx.values
		local subfolder = type(values.subfolder) == "string" and values.subfolder or "YouTube"
		local formatValue = values.format == "m4a" and "m4a" or "webm"
		local shown = subfolder ~= "" and subfolder or "YouTube"
		local field = div():style(styles.field)
			:input({ name = "ytdl:subfolder", value = subfolder, oninput = typedSubfolder, onsubmit = submitSubfolder })
			:children(text(shown):style(styles.fieldText))
		return div():style(styles.column):children({
			div():style(styles.row):children({
				text("Subfolder"):style(styles.label),
				field
			}),
			div():style(styles.row):children({
				text("Format"):style(styles.label),
				formatButton(styles, formatValue == "webm", "Opus (webm)", SET_OPUS),
				formatButton(styles, formatValue == "m4a", "AAC (m4a)", SET_AAC)
			}),
			text("Saved under your music folder; added to the library after each download."):style(styles.copy)
		})
	end,
	---@param app beat.App
	---@param _ctx beat.PluginSettingsContext
	---@return number
	height = function(app, _ctx)
		local theme = app.services.appearance.theme
		return theme:px(ROW_HEIGHT * 2 + COPY_HEIGHT) + theme:space(GAP * 2)
	end
}

return settings
