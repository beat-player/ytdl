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
local metrics = require("beat.app.components.helpers.metrics")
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
---@field value wonderland.StyleBuilder # The control column every row lines its control up in
---@field valueX number # Where that column starts inside the card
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
---@field stepper wonderland.StyleBuilder
---@field stepButton wonderland.StyleBuilder
---@field stepGlyph wonderland.StyleBuilder
---@field stepValueBox wonderland.StyleBuilder
---@field stepValue wonderland.StyleBuilder
---@field caption wonderland.StyleBuilder?
---@field toggleRow wonderland.StyleBuilder

---@type table<beat.Theme, table<number, beat.ytdl.SettingsStyles>>
local styleCache = setmetatable({}, { __mode = "k" })

---@param app beat.App
---@param theme beat.Theme
---@param width number
---@return beat.ytdl.SettingsStyles
local function stylesFor(app, theme, width)
	local byWidth = styleCache[theme]
	if byWidth == nil then
		byWidth = {}
		styleCache[theme] = byWidth
	end
	local found = byWidth[width]
	if found ~= nil then return found end

	local gap = theme:space(GAP)
	-- One label column for every row, so the controls all start at the same x.
	local labelWidth = math.max(theme:px(96), math.min(theme:px(160), math.floor(width * 0.3)))
	local valueWidth = math.max(theme:px(120), width - labelWidth - gap)
	local buttonGap = theme:px(6)
	local buttonWidth = math.max(theme:px(56), math.min(theme:px(126), math.floor((valueWidth - buttonGap) / 2)))
	local formatWidth = math.min(theme:px(160), valueWidth)
	local iconSize = theme:px(16)
	local formatPad = theme:px(10)
	local formatGap = theme:px(6)
	local radius = theme:radius("sm")
	-- The stepper is beat-musicbrainz's: square buttons either side of a bold value.
	local stepSize = theme:px(28)
	local stepValueWidth = theme:px(52)
	local stepGap = theme:px(8)
	local _, toggleWidth = settingsList.toggle(app, { on = false, onClick = typedAutoMatch(true) })
	local captionWidth = valueWidth - toggleWidth - gap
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
		row = sty():row():w(width):h(theme:px(ROW_HEIGHT)):gap(gap):align("center"),
		label = theme:s():w(labelWidth):text(theme:type("sm")):weight("semibold"):fg(theme:color("text")):ellipsis(),
		value = sty():row():w(valueWidth):h(theme:px(ROW_HEIGHT)):gap(buttonGap):align("center"),
		valueX = labelWidth + gap,
		field = sty()
			:w(valueWidth):h(theme:px(ROW_HEIGHT)):row():align("center")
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
		stepper = sty():row():h(stepSize):gap(stepGap):align("center"),
		stepButton = sty()
			:size(stepSize, stepSize):radius(radius):row():align("center"):justify("center")
			:bg(theme:color("elevated")):border(theme:px(1), theme:color("border")),
		stepGlyph = theme:s():text(theme:type("md")):weight("semibold"):fg(theme:color("text")),
		stepValueBox = sty():w(stepValueWidth):h(stepSize):row():align("center"):justify("center"),
		stepValue = theme:s():text(theme:type("base")):weight("bold"):fg(theme:color("text")),
		-- Beside the switch, what it does; left out where the card is too narrow to say it.
		caption = captionWidth >= theme:px(96)
			and theme:s():w(captionWidth):text(theme:type("sm")):fg(theme:color("muted")):ellipsis()
			or nil,
		toggleRow = sty():row():w(valueWidth):h(theme:px(ROW_HEIGHT)):gap(gap):align("center")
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

--- The left edge of the format button's menu: the card's content is centred in the page column,
--- and the button starts the control column `valueX` in from the card's left edge.
---@param app beat.App
---@param ctx beat.PluginSettingsContext
---@param theme beat.Theme
---@param valueX number
---@param window { width: number, height: number }
---@return number
local function formatMenuX(app, ctx, theme, valueX, window)
	local uiCtx = app:ui(window)
	-- The content box starts after the sidebar and the page padding; measured from the left, the
	-- body's scroll bar on its right does not move it.
	local center = metrics.sidebarWidth(app, window.width) + metrics.pad(app, window.width) + uiCtx.contentWidth / 2
	return center - ctx.width / 2 + valueX
end

---@param styles beat.ytdl.SettingsStyles
---@param label string
---@param control wonderland.Element
---@return wonderland.Element
local function settingRow(styles, label, control)
	return div():style(styles.row):children({ text(label):style(styles.label), control })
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
		local styles = stylesFor(app, theme, ctx.width)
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
				x = formatMenuX(app, ctx, theme, styles.valueX, window),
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
		local toggle = settingsList.toggle(app, {
			on = autoMatch,
			onClick = typedAutoMatch(not autoMatch)
		})
		local toggleChildren = { toggle }
		local caption = styles.caption
		if caption ~= nil then
			toggleChildren[2] = text("Tag albums after they download"):style(caption)
		end
		local stepper = div():style(styles.stepper):children({
			div():style(styles.stepButton)
				:onClick(ctx.set("parallelDownloads", math.max(MIN_PARALLEL, parallel - 1)))
				:children({ text("−"):style(styles.stepGlyph) }),
			div():style(styles.stepValueBox):children({ text(tostring(parallel)):style(styles.stepValue) }),
			div():style(styles.stepButton)
				:onClick(ctx.set("parallelDownloads", math.min(MAX_PARALLEL, parallel + 1)))
				:children({ text("+"):style(styles.stepGlyph) })
		})
		return div():style(styles.column):children({
			settingRow(styles, "Subfolder", field),
			settingRow(styles, "Format", div():style(styles.value):children({ formatButton })),
			settingRow(styles, "Thumbnail", div():style(styles.value):children({
				textButton(styles, not keepThumbnail, "Crop square", SET_CROP_THUMBNAIL),
				textButton(styles, keepThumbnail, "Keep as is", SET_KEEP_THUMBNAIL)
			})),
			settingRow(styles, "Parallel downloads", div():style(styles.value):children({ stepper })),
			settingRow(styles, "MusicBrainz", div():style(styles.toggleRow):children(toggleChildren))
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
