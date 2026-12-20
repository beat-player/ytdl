-- The plugin's settings card on the Plugins page: where downloads go inside the music folder, the
-- format a new download starts with, whether thumbnails are cropped square, how many tracks
-- download at once, and whether finished albums are matched on MusicBrainz automatically. The
-- format control is the same floating dropdown the downloads page uses, and the concurrency
-- stepper follows the MusicBrainz plugin's settings card. The card is given only a theme and a
-- width (not the window's UI context), so it builds its rows from wonderland directly, the way
-- beat's own settings cards do.
local wonderland = require("wonderland")
local ui = require("beat-ui")
local settingsList = require("beat.app.components.settings_list")
local formatmenu = require("beat-ytdl.formatmenu")

local div, text, sty = wonderland.div, wonderland.text, wonderland.sty

---@type beat.PluginSettingMessage
local SET_KEEP_THUMBNAIL = { type = "pluginSetting", plugin = "ytdl", key = "keepThumbnail", value = true }
---@type beat.PluginSettingMessage
local SET_CROP_THUMBNAIL = { type = "pluginSetting", plugin = "ytdl", key = "keepThumbnail", value = false }

---@param value boolean
---@return beat.PluginSettingMessage
local function typedAutoMatch(value)
	return { type = "pluginSetting", plugin = "ytdl", key = "autoMatch", value = value }
end

---@param value string
---@return beat.PluginSettingMessage
local function typedSubfolder(value)
	return { type = "pluginSetting", plugin = "ytdl", key = "subfolder", value = value }
end

---@return nil
local function submitSubfolder() return nil end

local ROW_HEIGHT = 34
local BUTTON_HEIGHT = 32
local GAP = 10
local MIN_PARALLEL = 1
local MAX_PARALLEL = 4
local DEFAULT_PARALLEL = 3

---@param value unknown
---@return number
local function parallelOf(value)
	local number = nil
	if type(value) == "number" then
		number = value
	elseif type(value) == "string" then
		number = tonumber(value)
	end
	if number == nil or number ~= number then number = DEFAULT_PARALLEL end
	number = math.floor(number + 0.5)
	if number < MIN_PARALLEL then return MIN_PARALLEL end
	if number > MAX_PARALLEL then return MAX_PARALLEL end
	return number
end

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
---@field formatButton wonderland.StyleBuilder
---@field formatButtonHover wonderland.StyleBuilder
---@field formatLabel wonderland.StyleBuilder
---@field formatWidth number
---@field buttonWidth number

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
	local gap = theme:space(GAP)
	local buttonWidth = math.max(
		theme:px(56),
		math.min(theme:px(126), math.floor((width - labelWidth - gap - theme:px(6)) / 2))
	)
	local fieldWidth = math.max(theme:px(80), width - labelWidth - gap)
	local formatWidth = math.max(theme:px(100), math.min(theme:px(160), width - labelWidth - gap))
	local iconSize = theme:px(16)
	local formatPad = theme:px(10)
	local formatGap = theme:px(6)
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
		column = sty():w(width):column():gap(gap),
		row = sty():row():w(width):h(theme:px(ROW_HEIGHT)):gap(gap):align("center"):justify("space-between"),
		label = theme:s():w(labelWidth):text(theme:type("sm")):fg(theme:color("text")):ellipsis(),
		field = sty()
			:w(fieldWidth):h(theme:px(ROW_HEIGHT)):row():align("center")
			:pad(0, theme:px(10), 0, theme:px(10)):radius(radius):bg(theme:color("bg"))
			:border(theme:px(1), theme:color("border")),
		fieldText = theme:s():wrel(1.0):text(theme:type("sm")):fg(theme:color("text")):ellipsis(),
		primary = buttonStyle(true),
		secondary = buttonStyle(false),
		primaryLabel = theme:s():text(theme:type("sm")):weight("semibold"):fg(theme.accentInk),
		secondaryLabel = theme:s():text(theme:type("sm")):weight("semibold"):fg(theme:color("text")),
		formatButton = sty()
			:row():w(formatWidth):h(theme:px(BUTTON_HEIGHT)):pad(0, formatPad, 0, formatPad):gap(formatGap):align("center")
			:radius(radius):bg(theme:color("hover")):border(theme:px(1), theme:color("border")),
		formatButtonHover = sty()
			:row():w(formatWidth):h(theme:px(BUTTON_HEIGHT)):pad(0, formatPad, 0, formatPad):gap(formatGap):align("center")
			:radius(radius):bg(theme:color("active")):border(theme:px(1), theme:color("border")),
		formatLabel = theme:s():w(formatWidth - formatPad * 2 - iconSize - formatGap):text(theme:type("sm")):weight("semibold"):fg(theme:color("text")):ellipsis(),
		formatWidth = formatWidth,
		buttonWidth = buttonWidth
	}
	byWidth[width] = styles
	return styles
end

---@param styles beat.ytdl.SettingsStyles
---@param selected boolean
---@param label string
---@param message beat.PluginSettingMessage
---@return wonderland.Element
local function textButton(styles, selected, label, message)
	local button = div():style(selected and styles.primary or styles.secondary):onClick(message)
	return button:children(text(label):style(selected and styles.primaryLabel or styles.secondaryLabel))
end

--- The left edge of the format button's menu: the card's content is centred in the page column, so
--- the card inner width's right edge is the content box centre plus half the view width.
---@param app beat.App
---@param ctx beat.PluginSettingsContext
---@param theme beat.Theme
---@param formatWidth number
---@param window { width: number, height: number }
---@return number
local function formatMenuX(app, ctx, theme, formatWidth, window)
	local uiCtx = app:ui(window)
	local pad = theme:space(uiCtx.mobile and 16 or 32)
	local center = window.width - pad - uiCtx.contentWidth / 2
	return center + ctx.width / 2 - formatWidth
end

---@type beat.PluginSettingsDefinition
local settings = {
	title = "YouTube downloads",
	defaults = {
		subfolder = "YouTube",
		format = "m4a",
		keepThumbnail = false,
		autoMatch = true,
		parallelDownloads = DEFAULT_PARALLEL
	},
	---@param app beat.App
	---@param ctx beat.PluginSettingsContext
	---@return wonderland.Element
	view = function(app, ctx)
		local theme = app.services.appearance.theme
		local styles = stylesFor(theme, ctx.width)
		local values = ctx.values
		local subfolder = type(values.subfolder) == "string" and values.subfolder or "YouTube"
		local formatValue = values.format == "m4a" and "m4a" or "webm"
		local keepThumbnail = values.keepThumbnail == true
		local autoMatch = values.autoMatch ~= false
		local parallel = parallelOf(values.parallelDownloads)
		local shown = subfolder ~= "" and subfolder or "YouTube"
		local window = assert(app.window)
		local field = div():style(styles.field)
			:input({ name = "ytdl:subfolder", value = subfolder, oninput = typedSubfolder, onsubmit = submitSubfolder })
			:children(text(shown):style(styles.fieldText))
		local formatButton = div():style(styles.formatButton):hover(styles.formatButtonHover)
			:onClick({
				type = "open",
				overlay = "ytdl:formatMenu",
				target = "settings",
				plugin = ctx.plugin,
				format = formatValue,
				x = formatMenuX(app, ctx, theme, styles.formatWidth, window),
				width = styles.formatWidth,
				buttonHeight = theme:px(BUTTON_HEIGHT)
			})
			:children({
				text(formatmenu.names[formatValue] or ""):style(styles.formatLabel),
				ui.icon(app:ui(window), {
					name = "chevronDown",
					size = theme:px(16),
					colour = theme:color("muted")
				})
			})
		local toggle, toggleWidth = settingsList.toggle(app, {
			on = autoMatch,
			onClick = typedAutoMatch(not autoMatch)
		})
		local thumbGap = theme:px(6)
		local thumbWidth = styles.buttonWidth * 2 + thumbGap
		local brainzGap = theme:space(GAP)
		local brainzLabelWidth = math.max(theme:px(80), ctx.width - toggleWidth - brainzGap)
		local brainzLabel = theme:s():w(brainzLabelWidth):text(theme:type("sm")):fg(theme:color("text")):ellipsis()
		local stepButton = theme:px(28)
		local stepValueWidth = theme:px(36)
		local stepGap = theme:px(8)
		local stepControlWidth = stepButton * 2 + stepValueWidth + stepGap * 2
		local stepLabelWidth = math.max(theme:px(80), ctx.width - stepControlWidth - theme:space(GAP))
		local stepBase = sty()
			:size(stepButton, stepButton):radius(theme:radius("sm")):row():align("center"):justify("center")
			:bg(theme:color("elevated")):border(theme:px(1), theme:color("border"))
		local stepGlyph = theme:s():text(theme:type("md")):weight("semibold"):fg(theme:color("text"))
		local stepLabel = theme:s():w(stepLabelWidth):text(theme:type("sm")):fg(theme:color("text")):ellipsis()
		local stepValue = theme:s():text(theme:type("sm")):weight("semibold"):fg(theme:color("text"))
		local stepper = div()
			:style(sty():row():w(stepControlWidth):h(stepButton):gap(stepGap):align("center"):justify("center"))
			:children({
				div():style(stepBase)
					:onClick(ctx.set("parallelDownloads", math.max(MIN_PARALLEL, parallel - 1)))
					:children({ text("−"):style(stepGlyph) }),
				div():style(sty():w(stepValueWidth):h(stepButton):row():align("center"):justify("center")):children({
					text(tostring(parallel)):style(stepValue)
				}),
				div():style(stepBase)
					:onClick(ctx.set("parallelDownloads", math.min(MAX_PARALLEL, parallel + 1)))
					:children({ text("+"):style(stepGlyph) })
			})
		return div():style(styles.column):children({
			div():style(styles.row):children({
				text("Subfolder"):style(styles.label),
				field
			}),
			div():style(styles.row):children({
				text("Format"):style(styles.label),
				formatButton
			}),
			div():style(styles.row):children({
				text("Thumbnail"):style(styles.label),
				div():style(sty():row():w(thumbWidth):h(theme:px(BUTTON_HEIGHT)):gap(thumbGap):align("center")):children({
					textButton(styles, not keepThumbnail, "Crop square", SET_CROP_THUMBNAIL),
					textButton(styles, keepThumbnail, "Keep as is", SET_KEEP_THUMBNAIL)
				})
			}),
			div():style(styles.row):children({
				text("Parallel downloads"):style(stepLabel),
				stepper
			}),
			div():style(styles.row):children({
				text("Tag albums with MusicBrainz after download"):style(brainzLabel),
				toggle
			})
		})
	end,
	---@param app beat.App
	---@param _ctx beat.PluginSettingsContext
	---@return number
	height = function(app, _ctx)
		local theme = app.services.appearance.theme
		return theme:px(ROW_HEIGHT) * 5 + theme:space(GAP) * 4
	end
}

return settings
