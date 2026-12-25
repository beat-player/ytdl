-- The downloads page: one field searches YouTube or takes a pasted link, playlists open into a
-- preview of their tracks before anything downloads, the format control stays compact, and the
-- download queue shows progress, cancel, wrapped errors and finished albums with their library
-- actions.
local wonderland = require("wonderland")
local ui = require("beat-ui")
local cache = require("beat-ui.cache")
local measure = require("beat-ui.measure")
local textWidth = require("beat.app.components.helpers.measure")
local url = require("beat-ytdl.url")
local byteFormat = require("beat-ytdl.format")
local meta = require("beat-ytdl.meta")
local naming = require("beat-ytdl.naming")
local downloads = require("beat-ytdl.downloads")
local formatmenu = require("beat-ytdl.formatmenu")
local platform = require("beat.platform")
local metrics = require("beat.app.components.helpers.metrics")

local div, text, sty = wonderland.div, wonderland.text, wonderland.sty

-- How thick a border is, in unscaled pixels: the app's own. A box counts it in its padding.
local BORDER = 2

---@class beat.ytdl.FormatAnchor
---@field x number
---@field y number
---@field width number

---@class beat.ytdl.PageState: beat.PageState
---@field format "webm"|"m4a"
---@field formatAnchor beat.ytdl.FormatAnchor?

---@class beat.ytdl.PageHandlers
---@field input fun(value: string): beat.ytdl.QueryMessage
---@field submit fun(): beat.ytdl.SubmitMessage

---@type beat.ytdl.SubmitMessage
local SUBMIT = { type = "ytdl:submit", custom = true }
---@type beat.ytdl.ClearMessage
local CLEAR = { type = "ytdl:clear", custom = true }
---@type beat.ytdl.ClosePlaylistMessage
local BACK_TO_RESULTS = { type = "ytdl:closePlaylist", custom = true }
---@type beat.ytdl.SearchMoreMessage
local SEARCH_MORE = { type = "ytdl:searchMore", custom = true }
---@type beat.ytdl.ToggleFormatMessage
local TOGGLE_FORMAT = { type = "ytdl:toggleFormat", custom = true }

---@param value string
---@return beat.ytdl.QueryMessage
local function typedQuery(value)
	return { type = "ytdl:query", custom = true, value = value }
end

---@return beat.ytdl.SubmitMessage
local function submitDraft()
	return SUBMIT
end

---@type beat.ytdl.PageHandlers
local PAGE_HANDLERS = { input = typedQuery, submit = submitDraft }

---@param message beat.AnyMessage
---@return message is beat.ytdl.QueryMessage
local function isQuery(message)
	return message.type == "ytdl:query"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.FormatMessage
local function isFormat(message)
	return message.type == "ytdl:format"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.SubmitMessage
local function isSubmit(message)
	return message.type == "ytdl:submit"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.ToggleFormatMessage
local function isToggleFormat(message)
	return message.type == "ytdl:toggleFormat"
end

---@class beat.ytdl.PageStyles
---@field gap number
---@field columnWidth number
---@field panelPad number
---@field panelInner number
---@field headerHeight number
---@field headerTextWidth number
---@field title wonderland.StyleBuilder
---@field formatWidth number
---@field formatHeight number
---@field formatButton wonderland.StyleBuilder
---@field formatButtonHover wonderland.StyleBuilder
---@field formatLabel wonderland.StyleBuilder
---@field iconSize number
---@field searchRowHeight number
---@field searchRow wonderland.StyleBuilder
---@field searchButtonWidth number
---@field searchFieldWidth number
---@field toolbarHeight number
---@field toolbar wonderland.StyleBuilder
---@field tabWidth number
---@field tabHeight number
---@field toolbarInfoWidth number
---@field tabs wonderland.StyleBuilder
---@field toolbarInfoBox wonderland.StyleBuilder
---@field toolbarInfoFace wonderland.StyleBuilder
---@field toolbarInfo table<number, wonderland.StyleBuilder> # By the measured width of the text
---@field messageBoxPad number
---@field messageText wonderland.StyleBuilder
---@field messageError wonderland.StyleBuilder
---@field messageFaint wonderland.StyleBuilder
---@field detailSize number
---@field detailLineHeight number
---@field resultThumbW number
---@field resultThumbH number
---@field resultRowHeight number
---@field resultRow wonderland.StyleBuilder
---@field resultRowHover wonderland.StyleBuilder
---@field resultTextWidth number
---@field resultVideoTextWidth number
---@field resultTitle wonderland.StyleBuilder
---@field resultSubtitle wonderland.StyleBuilder
---@field resultVideoTitle wonderland.StyleBuilder
---@field resultVideoSubtitle wonderland.StyleBuilder
---@field resultText wonderland.StyleBuilder
---@field resultVideoText wonderland.StyleBuilder
---@field resultCount wonderland.StyleBuilder
---@field resultMeta wonderland.StyleBuilder
---@field resultTrailingWidth number
---@field resultButtonWidth number
---@field resultInactiveButton wonderland.StyleBuilder
---@field resultInactiveLabel wonderland.StyleBuilder
---@field moreRowHeight number
---@field moreRow wonderland.StyleBuilder
---@field previewBackHeight number
---@field previewBackRow wonderland.StyleBuilder
---@field previewHeaderHeight number
---@field previewThumbW number
---@field previewThumbH number
---@field previewTextWidth number
---@field previewTitle wonderland.StyleBuilder
---@field previewSubtitle wonderland.StyleBuilder
---@field previewCount wonderland.StyleBuilder
---@field previewText wonderland.StyleBuilder
---@field trackRowHeight number
---@field trackRow wonderland.StyleBuilder
---@field trackRowHover wonderland.StyleBuilder
---@field trackCheckboxSize number
---@field trackCheckboxTarget number
---@field trackIndexWidth number
---@field trackThumbW number
---@field trackThumbH number
---@field trackDurationWidth number
---@field trackTextWidth number
---@field trackTitle wonderland.StyleBuilder
---@field trackSubtitle wonderland.StyleBuilder
---@field trackIndex wonderland.StyleBuilder
---@field trackDuration wonderland.StyleBuilder
---@field trackTitleMuted wonderland.StyleBuilder
---@field trackSubtitleMuted wonderland.StyleBuilder
---@field trackTextWidthMuted number
---@field trackStatusBox wonderland.StyleBuilder
---@field trackBoxDisabled wonderland.StyleBuilder
---@field trackTargetDisabled wonderland.StyleBuilder
---@field previewActionsHeight number
---@field previewActions wonderland.StyleBuilder
---@field previewSelectButtonWidth number
---@field previewSelectedWidth number
---@field previewDownloadWidth number
---@field downloadLabel wonderland.StyleBuilder
---@field disabledButton wonderland.StyleBuilder
---@field disabledLabel wonderland.StyleBuilder
---@field downloadsHeadHeight number
---@field downloadsHead wonderland.StyleBuilder
---@field downloadsTitle wonderland.StyleBuilder
---@field clearWidth number
---@field emptyHeight number
---@field emptyBox wonderland.StyleBuilder
---@field emptyText wonderland.StyleBuilder
---@field jobPanelPad number
---@field jobPanelGap number
---@field jobTopHeight number
---@field jobCancelWidth number
---@field jobDismissSize number
---@field jobStatusGap number
---@field jobTopRow wonderland.StyleBuilder
---@field jobStatusRow table<number, wonderland.StyleBuilder> # By width: the status text's and its button's
---@field jobTitle table<number, wonderland.StyleBuilder> # By width, what the status leaves
---@field jobStatus table<"muted"|"success"|"danger", wonderland.StyleBuilder>
---@field jobSourceRow wonderland.StyleBuilder
---@field jobSource table<number, wonderland.StyleBuilder> # The source line by width, which a pill beside it shortens
---@field jobDetail wonderland.StyleBuilder
---@field problemRowHeight number
---@field problemGap number
---@field problemRow wonderland.StyleBuilder
---@field problemMarkerFailed wonderland.StyleBuilder
---@field problemMarkerSkipped wonderland.StyleBuilder
---@field problemTitle table<number, wonderland.StyleBuilder> # By width, which the reason pill decides
---@field problemMore wonderland.StyleBuilder
---@field pillHeight number
---@field pillFace table<"danger"|"muted", wonderland.StyleBuilder>
---@field pillBox table<number, wonderland.StyleBuilder> # By width
---@field jobActionsHeight number
---@field jobActions wonderland.StyleBuilder
---@field jobMatchWidth number
---@field jobOpenWidth number
---@field jobAgainWidth number

---@param ctx beat.ui.Context
---@param column number
---@param mobile boolean
---@return beat.ytdl.PageStyles
local function buildStyles(ctx, column, mobile)
	local theme = ctx.theme
	local gap = ctx:space(16)
	local pad = ctx:px(12)
	local inner = column - pad * 2
	local titleSize = ctx:type("xxl")
	local titleHeight = math.floor(titleSize * 1.25)
	local formatWidth = ctx:px(160)
	local formatHeight = ctx:px(32)
	local formatPad = ctx:px(10)
	local iconSize = ctx:px(16)
	local formatGap = ctx:px(6)
	local formatLabelWidth = formatWidth - formatPad * 2 - iconSize - formatGap
	local headerTextWidth = math.max(ctx:px(100), column - formatWidth - ctx:px(12))
	local headerHeight = math.max(titleHeight, formatHeight)

	local searchButtonWidth = ctx:px(96)
	local searchRowHeight = ctx:px(38)
	local searchFieldWidth = math.max(ctx:px(120), column - searchButtonWidth - ctx:px(8))
	local toolbarHeight = ctx:px(34)
	local tabWidth = ctx:px(104)
	local tabHeight = ctx:px(30)
	local toolbarInfoWidth = math.max(ctx:px(80), column - tabWidth * 2 - ctx:px(6) - ctx:px(12))

	local detailSize = ctx:type("sm")
	local detailLineHeight = math.floor(detailSize * 1.4)
	local messagePad = ctx:px(14)

	-- Smaller pictures at phone width leave the title more of the row.
	local resultThumbW = mobile and ctx:px(64) or ctx:px(128)
	local resultThumbH = mobile and ctx:px(36) or ctx:px(72)
	local resultRowHeight = resultThumbH + ctx:px(16)
	local listPad = ctx:px(8)
	local rowPad = ctx:px(8)
	-- Every list row spans the list's inner width (the padding is inside that width), and its
	-- children share that same inner box: the result, track and download rows all use it.
	local rowWidth = column - listPad * 2
	local rowInner = rowWidth - rowPad * 2
	local resultGap = ctx:px(12)
	-- Room for an hour-long video's "1:11:15".
	local metaWidth = mobile and ctx:px(50) or ctx:px(56)
	local countWidth = mobile and ctx:px(78) or ctx:px(96)
	local chevronWidth = mobile and 0 or ctx:px(20)
	-- Wide enough for the longest state the button shows, "Downloading…", with some padding.
	local resultButtonWidth = mobile and ctx:px(96) or ctx:px(112)
	local resultTextWidth = math.max(
		ctx:px(72),
		rowInner - resultThumbW - countWidth - (chevronWidth > 0 and chevronWidth or 0)
			- resultGap * (chevronWidth > 0 and 3 or 2)
	)
	local resultVideoTextWidth = math.max(
		ctx:px(72),
		rowInner - resultThumbW - metaWidth - resultButtonWidth - resultGap * 3
	)
	local moreRowHeight = ctx:px(36)

	local previewBackHeight = ctx:px(34)
	local previewThumbW = mobile and ctx:px(96) or ctx:px(128)
	local previewThumbH = mobile and ctx:px(54) or ctx:px(72)
	local previewTextWidth = math.max(ctx:px(100), column - previewThumbW - ctx:px(12))
	local previewTitleSize = mobile and ctx:type("lg") or ctx:type("xl")
	local previewTitleHeight = math.floor(previewTitleSize * 1.3)
	local previewTextHeight = ctx:px(18)
	local previewHeaderHeight = math.max(previewThumbH, previewTitleHeight + ctx:px(4) + previewTextHeight * 2)

	local trackRowHeight = ctx:px(52)
	local trackPad = ctx:px(6)
	local trackRowWidth = rowWidth
	local trackInner = trackRowWidth - trackPad * 2
	local trackGap = ctx:px(8)
	local trackCheckboxSize = ctx:px(20)
	local trackCheckboxTarget = ctx:px(30)
	local trackIndexWidth = mobile and ctx:px(20) or ctx:px(26)
	local trackThumbW = mobile and ctx:px(48) or ctx:px(64)
	local trackThumbH = mobile and ctx:px(27) or ctx:px(36)
	local trackDurationWidth = ctx:px(40)
	local trackTextWidth = math.max(
		ctx:px(60),
		trackInner - trackCheckboxTarget - trackIndexWidth - trackThumbW - trackDurationWidth - trackGap * 4
	)
	-- A row that cannot be downloaded says why in a pill where its duration would be, which takes
	-- more room.
	local trackStatusWidth = mobile and ctx:px(104) or ctx:px(116)
	local trackTextWidthMuted = math.max(ctx:px(40), trackTextWidth + trackDurationWidth - trackStatusWidth)
	local previewActionsHeight = ctx:px(36)
	-- At phone width the buttons are sized to their labels so "N of M selected" fits between them.
	local previewSelectButtonWidth = mobile and ctx:px(112) or ctx:px(136)
	local previewDownloadWidth = mobile and ctx:px(128) or ctx:px(152)
	local previewSelectedWidth = math.max(
		ctx:px(60),
		column - previewSelectButtonWidth - previewDownloadWidth - ctx:px(8) * 3
	)

	local downloadsHeadHeight = ctx:px(30)
	local clearWidth = ctx:px(132)
	local emptyHeight = ctx:px(52)

	local jobPanelPad = ctx:px(12)
	local jobPanelGap = ctx:px(8)
	local jobInner = column - jobPanelPad * 2
	local jobTopHeight = ctx:px(26)
	local jobCancelWidth = ctx:px(78)
	local jobDismissSize = ctx:px(24)
	local statusGap = ctx:px(8)
	local jobActionsHeight = ctx:px(30)
	local jobMatchWidth = ctx:px(178)
	local jobOpenWidth = ctx:px(98)
	local jobAgainWidth = ctx:px(140)
	local pillHeight = ctx:px(20)
	local problemRowHeight = ctx:px(26)
	local markerSize = ctx:px(8)
	---@param token "danger"|"muted"
	---@return wonderland.StyleBuilder
	local function marker(token)
		return sty():size(markerSize, markerSize):radius(ctx:radius("full")):bg(ctx:color(token))
	end

	return {
		gap = gap,
		columnWidth = column,
		panelPad = pad,
		panelInner = inner,
		headerHeight = headerHeight,
		headerTextWidth = headerTextWidth,
		title = ctx:s():w(headerTextWidth):h(titleHeight):text(titleSize):weight("bold"):fg(ctx:color("text")):ellipsis(),
		formatWidth = formatWidth,
		formatHeight = formatHeight,
		formatButton = sty()
			:row():w(formatWidth):h(formatHeight):pad(0, formatPad - ctx:px(BORDER), 0, formatPad - ctx:px(BORDER)):gap(formatGap):align("center")
			:radius(ctx:radius("sm")):bg(ctx:color("hover")):border(ctx:px(BORDER), ctx:color("border")),
		formatButtonHover = sty()
			:row():w(formatWidth):h(formatHeight):pad(0, formatPad - ctx:px(BORDER), 0, formatPad - ctx:px(BORDER)):gap(formatGap):align("center")
			:radius(ctx:radius("sm")):bg(ctx:color("active")):border(ctx:px(BORDER), ctx:color("border")),
		formatLabel = ctx:s():w(formatLabelWidth):text(ctx:type("sm")):weight("semibold"):fg(ctx:color("text")):ellipsis(),
		iconSize = iconSize,
		searchRowHeight = searchRowHeight,
		searchRow = sty():row():w(column):h(searchRowHeight):gap(ctx:px(8)):align("center"),
		searchButtonWidth = searchButtonWidth,
		searchFieldWidth = searchFieldWidth,
		toolbarHeight = toolbarHeight,
		toolbar = sty():row():w(column):h(toolbarHeight):gap(ctx:px(8)):align("center"):justify("space-between"),
		tabWidth = tabWidth,
		tabHeight = tabHeight,
		tabs = sty():row():w(tabWidth * 2 + ctx:px(6)):h(tabHeight):gap(ctx:px(6)):align("center"),
		toolbarInfoBox = sty():row():w(toolbarInfoWidth):h(toolbarHeight):align("center"):justify("end"),
		toolbarInfoWidth = toolbarInfoWidth,
		toolbarInfoFace = ctx:s():text(ctx:type("sm")):fg(ctx:color("muted")),
		toolbarInfo = {},
		messageBoxPad = messagePad,
		messageText = ctx:s():w(inner):text(detailSize):fg(ctx:color("muted")):ellipsis(),
		messageError = ctx:s():w(inner):text(detailSize):fg(ctx:color("danger")),
		messageFaint = ctx:s():w(inner):text(detailSize):fg(ctx:color("faint")):ellipsis(),
		detailSize = detailSize,
		detailLineHeight = detailLineHeight,
		resultThumbW = resultThumbW,
		resultThumbH = resultThumbH,
		resultRowHeight = resultRowHeight,
		resultRow = sty()
			:row():w(rowWidth):h(resultRowHeight):pad(0, rowPad, 0, rowPad):gap(resultGap):align("center")
			:radius(ctx:radius("sm")),
		resultRowHover = sty()
			:row():w(rowWidth):h(resultRowHeight):pad(0, rowPad, 0, rowPad):gap(resultGap):align("center")
			:radius(ctx:radius("sm")):bg(ctx:color("hover")),
		resultTextWidth = resultTextWidth,
		resultVideoTextWidth = resultVideoTextWidth,
		resultTitle = ctx:s():w(resultTextWidth):h(ctx:px(20)):text(ctx:type("base")):weight("semibold"):fg(ctx:color("text")):ellipsis(),
		resultSubtitle = ctx:s():w(resultTextWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis(),
		resultVideoTitle = ctx:s():w(resultVideoTextWidth):h(ctx:px(20)):text(ctx:type("base")):weight("semibold"):fg(ctx:color("text")):ellipsis(),
		resultVideoSubtitle = ctx:s():w(resultVideoTextWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis(),
		resultText = sty():column():w(resultTextWidth):h(ctx:px(40)):gap(ctx:px(2)):justify("center"),
		resultVideoText = sty():column():w(resultVideoTextWidth):h(ctx:px(40)):gap(ctx:px(2)):justify("center"),
		resultCount = ctx:s():w(countWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end"),
		resultMeta = ctx:s():w(metaWidth):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end"),
		resultTrailingWidth = countWidth,
		resultButtonWidth = resultButtonWidth,
		resultInactiveButton = sty()
			:row():w(resultButtonWidth):h(ctx:px(28)):justify("center"):align("center"):radius(ctx:radius("sm"))
			:bg(ctx:color("hover")):border(ctx:px(BORDER), ctx:color("border")),
		resultInactiveLabel = ctx:s():text(mobile and ctx:type("xs") or ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")),
		moreRowHeight = moreRowHeight,
		moreRow = sty():row():w(column):h(moreRowHeight):align("center"):justify("start"),
		previewBackHeight = previewBackHeight,
		previewBackRow = sty():row():w(column):h(previewBackHeight):align("center"):justify("space-between"),
		previewHeaderHeight = previewHeaderHeight,
		previewThumbW = previewThumbW,
		previewThumbH = previewThumbH,
		previewTextWidth = previewTextWidth,
		previewTitle = ctx:s():w(previewTextWidth):h(previewTitleHeight):text(previewTitleSize):weight("bold"):fg(ctx:color("text")):ellipsis(),
		previewSubtitle = ctx:s():w(previewTextWidth):h(previewTextHeight):text(ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")):ellipsis(),
		previewCount = ctx:s():w(previewTextWidth):h(previewTextHeight):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis(),
		previewText = sty():column():w(previewTextWidth):h(previewHeaderHeight):gap(ctx:px(2)):justify("center"),
		trackRowHeight = trackRowHeight,
		trackRow = sty()
			:row():w(trackRowWidth):h(trackRowHeight):pad(0, trackPad, 0, trackPad):gap(trackGap):align("center")
			:radius(ctx:radius("sm")),
		trackRowHover = sty()
			:row():w(trackRowWidth):h(trackRowHeight):pad(0, trackPad, 0, trackPad):gap(trackGap):align("center")
			:radius(ctx:radius("sm")):bg(ctx:color("hover")),
		trackCheckboxSize = trackCheckboxSize,
		trackCheckboxTarget = trackCheckboxTarget,
		trackIndexWidth = trackIndexWidth,
		trackThumbW = trackThumbW,
		trackThumbH = trackThumbH,
		trackDurationWidth = trackDurationWidth,
		trackTextWidth = trackTextWidth,
		trackTitle = ctx:s():w(trackTextWidth):h(ctx:px(18)):text(ctx:type("sm")):weight("semibold"):fg(ctx:color("text")):ellipsis(),
		trackSubtitle = ctx:s():w(trackTextWidth):h(ctx:px(16)):text(ctx:type("xs")):fg(ctx:color("muted")):ellipsis(),
		trackIndex = ctx:s():w(trackIndexWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end"),
		trackDuration = ctx:s():w(trackDurationWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end"),
		trackTextWidthMuted = trackTextWidthMuted,
		trackTitleMuted = ctx:s():w(trackTextWidthMuted):h(ctx:px(18)):text(ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")):ellipsis(),
		trackSubtitleMuted = ctx:s():w(trackTextWidthMuted):h(ctx:px(16)):text(ctx:type("xs")):fg(ctx:color("muted")):ellipsis(),
		trackStatusBox = sty():row():w(trackStatusWidth):h(ctx:px(24)):align("center"):justify("end"),
		trackBoxDisabled = sty():size(trackCheckboxSize, trackCheckboxSize):radius(ctx:radius("sm")):border(ctx:px(1.5), ctx:color("border")),
		trackTargetDisabled = sty():size(trackCheckboxTarget, trackCheckboxTarget):align("center"):justify("center"),
		previewActionsHeight = previewActionsHeight,
		previewActions = sty():row():w(column):h(previewActionsHeight):gap(ctx:px(8)):align("center"):justify("space-between"),
		previewSelectButtonWidth = previewSelectButtonWidth,
		previewSelectedWidth = previewSelectedWidth,
		previewDownloadWidth = previewDownloadWidth,
		downloadLabel = ctx:s():text(ctx:type("sm")):weight("semibold"):fg(ctx:color("text")),
		disabledButton = sty()
			:row():w(previewDownloadWidth):h(ctx:px(36)):justify("center"):align("center"):radius(ctx:radius("sm"))
			:bg(ctx:color("hover")):border(ctx:px(BORDER), ctx:color("border")),
		disabledLabel = ctx:s():text(ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")),
		downloadsHeadHeight = downloadsHeadHeight,
		downloadsHead = sty():row():w(column):h(downloadsHeadHeight):align("center"):justify("space-between"),
		downloadsTitle = ctx:s():text(ctx:type("lg")):weight("bold"):fg(ctx:color("text")),
		clearWidth = clearWidth,
		emptyHeight = emptyHeight,
		emptyBox = sty()
			:row():w(column):h(emptyHeight):align("center"):justify("center"):radius(ctx:radius("md"))
			:bg(ctx:color("surface")):border(ctx:px(BORDER), ctx:color("border")),
		emptyText = ctx:s():text(ctx:type("sm")):fg(ctx:color("faint")),
		jobPanelPad = jobPanelPad,
		jobPanelGap = jobPanelGap,
		jobTopHeight = jobTopHeight,
		jobCancelWidth = jobCancelWidth,
		jobDismissSize = jobDismissSize,
		jobStatusGap = statusGap,
		jobTopRow = sty():row():w(jobInner):h(jobTopHeight):gap(jobPanelGap):align("center"):justify("space-between"),
		jobStatusRow = {},
		jobTitle = {},
		jobStatus = {
			muted = ctx:s():text(ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")),
			success = ctx:s():text(ctx:type("sm")):weight("semibold"):fg(ctx:color("success")),
			danger = ctx:s():text(ctx:type("sm")):weight("semibold"):fg(ctx:color("danger"))
		},
		jobSourceRow = sty():row():w(jobInner):h(detailLineHeight):gap(ctx:px(8)):align("center"),
		jobSource = {},
		jobDetail = ctx:s():w(jobInner):h(detailLineHeight):text(detailSize):fg(ctx:color("muted")):ellipsis(),
		problemRowHeight = problemRowHeight,
		problemGap = ctx:px(2),
		problemRow = sty():row():w(jobInner):h(problemRowHeight):gap(ctx:px(10)):align("center"),
		problemMarkerFailed = marker("danger"),
		problemMarkerSkipped = marker("muted"),
		problemTitle = {},
		problemMore = ctx:s():w(jobInner):h(detailLineHeight):text(detailSize):fg(ctx:color("muted")):ellipsis(),
		pillHeight = pillHeight,
		pillFace = {
			danger = ctx:s():text(ctx:type("xs")):weight("semibold"):fg(ctx:color("danger")),
			muted = ctx:s():text(ctx:type("xs")):weight("semibold"):fg(ctx:color("muted"))
		},
		pillBox = {},
		jobActionsHeight = jobActionsHeight,
		jobActions = sty():row():w(jobInner):h(jobActionsHeight):gap(ctx:px(8)):align("center"):justify("end"),
		jobMatchWidth = jobMatchWidth,
		jobOpenWidth = jobOpenWidth,
		jobAgainWidth = jobAgainWidth
	}
end

--- The box for a thumbnail: the downloaded JPEG once it is there, otherwise a placeholder of the
--- same size, so rows never change height as pictures arrive.
---@type table<wonderland.Assets, table<string, wonderland.Asset|false>>
local thumbAssets = setmetatable({}, { __mode = "k" })

---@param assets wonderland.Assets
---@param path string
---@return wonderland.Asset?
local function loadThumbAsset(assets, path)
	if not pcall(assets.image, assets, path) then return nil end
	return assets:image(path)
end

---@param app beat.App
---@param service beat.ytdl.DownloadsService?
---@param key string?
---@param width number
---@param height number
---@return wonderland.Element
local function thumbnailBox(app, service, key, width, height)
	local path = nil
	if service ~= nil and type(key) == "string" and key ~= "" then path = service:thumbnailPath(key) end
	local assets = app.assets
	if path ~= nil and assets ~= nil then
		local byPath = thumbAssets[assets]
		if byPath == nil then
			byPath = {}
			thumbAssets[assets] = byPath
		end
		local asset = byPath[path]
		if asset == nil then
			local loaded = loadThumbAsset(assets, path)
			asset = loaded ~= nil and loaded or false
			byPath[path] = asset
		end
		if asset ~= false and asset ~= nil then
			local shown = asset
			return div():style(sty():size(width, height):radius(app.services.appearance.theme:radius("sm")):image(shown.texture, shown.uv))
		end
	end
	return div():style(sty():size(width, height):radius(app.services.appearance.theme:radius("sm")):bg(app.services.appearance.theme:color("elevated")))
end

-- Breaks an error message into explicit lines that fit `width`: Wonderland draws the lines it is
-- given and breaks none itself, and the whole message has to remain readable. A long path is cut
-- at a UTF-8 code point where no space or separator fits.
---@type table<string, { text: string, lines: number }>
local wrappedMessages = {}
local wrappedCount = 0

---@param value string
---@param size number
---@param width number
---@return string text
---@return number lines
local function wrapMessage(value, size, width)
	local key = width .. ":" .. size .. ":" .. value
	local known = wrappedMessages[key]
	if known ~= nil then return known.text, known.lines end

	---@param lineText string
	---@return string
	local function trimmed(lineText)
		return (lineText:gsub(" +$", ""))
	end
	---@param candidate string
	---@return boolean
	local function fits(candidate)
		return measure.estimate(candidate, size, 0.55) <= width
	end
	---@type string[]
	local lines = {}
	local line = ""
	for piece in value:gmatch("[^ \\/]*[ \\/]*") do
		if piece ~= "" then
			if line == "" or fits(trimmed(line .. piece)) then
				line = line .. piece
			else
				lines[#lines + 1] = trimmed(line)
				line = piece
			end
			while not fits(trimmed(line)) do
				local at, cut = 1, 0
				while at <= #line do
					local byte = line:byte(at) or 0
					local step = byte < 0x80 and 1 or (byte < 0xE0 and 2 or (byte < 0xF0 and 3 or 4))
					local nextAt = math.min(#line + 1, at + step)
					if cut ~= 0 and not fits(line:sub(1, nextAt - 1)) then break end
					cut, at = nextAt - 1, nextAt
				end
				if cut == 0 then cut = math.max(1, at - 1) end
				lines[#lines + 1] = line:sub(1, cut)
				line = line:sub(cut + 1)
			end
		end
	end
	local last = trimmed(line)
	if last ~= "" or #lines == 0 then lines[#lines + 1] = last end
	local result = { text = table.concat(lines, "\n"), lines = #lines }
	if wrappedCount >= 64 then
		wrappedMessages, wrappedCount = {}, 0
	end
	wrappedMessages[key] = result
	wrappedCount = wrappedCount + 1
	return result.text, result.lines
end

-- What a preview row that cannot be downloaded shows in place of its duration.
---@type table<"age_restricted"|"private"|"unavailable", string>
local UNPLAYABLE_LABELS = { age_restricted = "Age-restricted", private = "Private", unavailable = "Unavailable" }

-- A finished album card lists at most this many failed or skipped tracks, then how many more.
local PROBLEM_LINES = 5

--- A short label in a rounded box, sized to its measured text: why a row cannot be downloaded, why
--- a track failed. Boxes are kept by width in the page's styles.
---@param app beat.App
---@param ctx beat.ui.Context
---@param styles beat.ytdl.PageStyles
---@param label string
---@param tone "danger"|"muted"
---@return wonderland.Element
---@return number width
local function pill(app, ctx, styles, label, tone)
	local face = styles.pillFace[tone]
	local ink = textWidth.width(app, label, face) or measure.estimate(label, ctx:type("xs"), 0.55)
	local width = math.ceil(ink) + ctx:px(16)
	local box = styles.pillBox[width]
	if box == nil then
		box = sty()
			:row():w(width):h(styles.pillHeight):align("center"):justify("center"):radius(ctx:radius("full"))
			:bg(ctx:color("hover")):border(ctx:px(BORDER), ctx:color("border"))
		styles.pillBox[width] = box
	end
	return div():style(box):children({ text(label):style(face) }), width
end

--- A text face kept by width in `byWidth`, for lines whose width depends on what sits beside them.
---@param ctx beat.ui.Context
---@param byWidth table<number, wonderland.StyleBuilder>
---@param width number
---@param color "text"|"muted"
---@param size number
---@return wonderland.StyleBuilder
local function faceOfWidth(ctx, byWidth, width, color, size)
	local style = byWidth[width]
	if style == nil then
		style = ctx:s():w(width):text(size):fg(ctx:color(color)):ellipsis()
		byWidth[width] = style
	end
	return style
end

--- A track problem's reason as the pill shows it: "HTTP 403", "Age-restricted".
---@param reason string
---@return string
local function reasonLabel(reason)
	return (reason:gsub("^%l", string.upper))
end

---@param state "queued"|"active"|"done"
---@return string
local function downloadButtonLabel(state)
	if state == "active" then return "Downloading…" end
	if state == "queued" then return "Queued" end
	return "Downloaded"
end

---@type beat.PageSurface
local page = {}

---@param app beat.App
---@return beat.ytdl.PageState
function page.new(app)
	local values = app.services.settings:plugin("ytdl")
	---@type "webm"|"m4a"
	local formatValue = values.format == "webm" and "webm" or "m4a"
	return { format = formatValue }
end

---@param app beat.App
---@param pageInstance beat.PageInstance<beat.ytdl.PageState>
---@param message beat.AnyMessage
---@return boolean?
function page.update(app, pageInstance, message)
	local state = pageInstance.state
	if isQuery(message) then
		return false
	elseif isFormat(message) then
		state.format = message.format
	elseif isToggleFormat(message) then
		local anchor = state.formatAnchor
		app:act({
			type = "open",
			overlay = "ytdl:formatMenu",
			target = "page",
			format = state.format,
			x = anchor ~= nil and anchor.x or nil,
			y = anchor ~= nil and anchor.y or nil,
			width = anchor ~= nil and anchor.width or nil
		})
	elseif isSubmit(message) then
		local service = downloads.instance
		local query = service ~= nil and service.search.query or ""
		local parsed = url.classify(query)
		if parsed ~= nil then
			if parsed.kind == "video" then
				app:act({ type = "ytdl:enqueue", custom = true, input = query, format = state.format })
			else
				app:act({ type = "ytdl:openPlaylist", custom = true, input = query })
			end
		else
			local kind = service ~= nil and service.search.kind or "playlist"
			app:act({ type = "ytdl:search", custom = true, query = query, kind = kind })
		end
	else
		return false
	end
	app:refresh()
	return true
end

--- Where the format button is in the window, so the floating dropdown opens under it. The page
--- margin, sidebar, top bar and scroll offset decide it; the content column is centred in the
--- content box, which the UI context already describes in window pixels.
---@param app beat.App
---@param ctx beat.ui.Context
---@param styles beat.ytdl.PageStyles
---@param column number
---@param key string # The page's, which is what it scrolls under
---@return beat.ytdl.FormatAnchor
local function formatAnchor(app, ctx, styles, column, key)
	local theme = ctx.theme
	local screen = platform.screen()
	local inset = screen ~= nil and type(screen.top) == "number" and screen.top or 0
	local topbar = ctx.mobile and inset or (theme:px(64) + inset)
	local scroll = app.services.scroll:offset(key)
	-- Measured from the left: the content box starts after the sidebar and the page padding, while
	-- its right edge also gives way to the body's scroll bar.
	local contentLeft = metrics.sidebarWidth(app, ctx.width) + metrics.pad(app, ctx.width)
	local columnLeft = contentLeft + (ctx.contentWidth - column) / 2
	local buttonTop = topbar + theme:space(20) - scroll + (styles.headerHeight - styles.formatHeight) / 2
	return {
		x = columnLeft + column - styles.formatWidth,
		y = buttonTop + styles.formatHeight + theme:px(4),
		width = styles.formatWidth
	}
end

---@param styles beat.ytdl.PageStyles
---@param ctx beat.ui.Context
---@param state beat.ytdl.PageState
---@param column number
---@param menuOpen boolean
---@return wonderland.Element
local function headerView(styles, ctx, state, column, menuOpen)
	local formatName = formatmenu.names[state.format] or ""
	local formatButton = div():style(styles.formatButton):hover(styles.formatButtonHover)
		:onClick(TOGGLE_FORMAT)
		:children({
			text(formatName):style(styles.formatLabel),
			ui.icon(ctx, {
				name = menuOpen and "chevronUp" or "chevronDown",
				size = styles.iconSize,
				colour = ctx:color("muted")
			})
		})
	local header = div():style(sty():row():w(column):h(styles.headerHeight):gap(ctx:px(12)):align("center"):justify("space-between"))
		:children({ text("YouTube"):style(styles.title), formatButton })
	return header
end

---@param styles beat.ytdl.PageStyles
---@param app beat.App
---@param ctx beat.ui.Context
---@param service beat.ytdl.DownloadsService?
---@param column number
---@return wonderland.Element
---@return number
local function searchControlsView(styles, app, ctx, service, column)
	local query = service ~= nil and service.search.query or ""
	local kind = service ~= nil and service.search.kind or "playlist"
	local loading = service ~= nil and service.search.loading or false
	local count = service ~= nil and #service.search.items or 0
	local infoText = ""
	if loading then
		infoText = "Searching…"
	elseif count > 0 and query ~= "" then
		infoText = byteFormat.count(count, kind == "playlist" and "playlist" or "video")
	end

	local searchRow = div():style(styles.searchRow):children({
		ui.field(ctx, {
			name = "ytdl:search",
			value = query,
			placeholder = "Search YouTube or paste a link",
			oninput = PAGE_HANDLERS.input,
			onsubmit = PAGE_HANDLERS.submit,
			width = styles.searchFieldWidth
		}),
		ui.button(ctx, {
			label = "Search",
			onClick = SUBMIT,
			variant = "primary",
			height = ctx:px(36),
			width = styles.searchButtonWidth
		})
	})

	-- The count gets exactly its measured width, right-aligned in the room beside the tabs.
	local infoWidth = math.min(styles.toolbarInfoWidth, math.ceil(
		textWidth.width(app, infoText, styles.toolbarInfoFace) or measure.estimate(infoText, ctx:type("sm"), 0.55)
	) + ctx:px(2))
	local infoStyle = styles.toolbarInfo[infoWidth]
	if infoStyle == nil then
		infoStyle = ctx:s():w(infoWidth):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis()
		styles.toolbarInfo[infoWidth] = infoStyle
	end
	local toolbar = div():style(styles.toolbar):children({
		div():style(styles.tabs):children({
			ui.button(ctx, {
				label = "Playlists",
				onClick = { type = "ytdl:kind", custom = true, kind = "playlist" },
				variant = kind == "playlist" and "primary" or "secondary",
				height = styles.tabHeight,
				width = styles.tabWidth
			}),
			ui.button(ctx, {
				label = "Videos",
				onClick = { type = "ytdl:kind", custom = true, kind = "video" },
				variant = kind == "video" and "primary" or "secondary",
				height = styles.tabHeight,
				width = styles.tabWidth
			})
		}),
		div():style(styles.toolbarInfoBox):children({ text(infoText):style(infoStyle) })
	})
	return div():style(sty():column():w(column):h(styles.searchRowHeight + ctx:px(8) + styles.toolbarHeight):gap(ctx:px(8))):children({
		searchRow,
		toolbar
	}), styles.searchRowHeight + ctx:px(8) + styles.toolbarHeight
end

---@param styles beat.ytdl.PageStyles
---@param ctx beat.ui.Context
---@param column number
---@param color "muted"|"danger"|"faint"
---@param value string
---@return wonderland.Element
---@return number
local function messageBox(styles, ctx, column, color, value)
	local inner = column - styles.messageBoxPad * 2
	local lines = 1
	local shown = value
	local style
	if color == "danger" then
		shown, lines = wrapMessage(value, styles.detailSize, inner)
		style = ctx:s():w(inner):text(styles.detailSize):fg(ctx:color("danger"))
	elseif color == "faint" then
		style = ctx:s():w(inner):text(styles.detailSize):fg(ctx:color("faint")):ellipsis()
	else
		style = ctx:s():w(inner):text(styles.detailSize):fg(ctx:color("muted")):ellipsis()
	end
	local height = styles.messageBoxPad * 2 + styles.detailLineHeight * lines
	local box = div():style(
		sty()
			:row():w(column):h(height):pad(styles.messageBoxPad - ctx:px(BORDER)):radius(ctx:radius("md"))
			:bg(ctx:color("surface")):border(ctx:px(BORDER), ctx:color("border")):align("center")
	):children({ text(shown):style(style) })
	return box, height
end

---@param styles beat.ytdl.PageStyles
---@return wonderland.Element
---@return number
local function emptyResults(styles)
	return div():style(styles.emptyBox):children({
		text("No results yet"):style(styles.emptyText)
	}), styles.emptyHeight
end

---@param styles beat.ytdl.PageStyles
---@param app beat.App
---@param ctx beat.ui.Context
---@param service beat.ytdl.DownloadsService?
---@param state beat.ytdl.PageState
---@param column number
---@return wonderland.Element
---@return number
local function searchContentView(styles, app, ctx, service, state, column)
	local search = service ~= nil and service.search or nil
	if search == nil then
		return emptyResults(styles)
	end
	if search.error ~= nil then
		return messageBox(styles, ctx, column, "danger", search.error)
	end
	if search.loading and #search.items == 0 then
		return messageBox(styles, ctx, column, "muted", "Searching…"),
			styles.messageBoxPad * 2 + styles.detailLineHeight
	end
	if #search.items == 0 then
		if search.query == "" then
			return emptyResults(styles)
		end
		return messageBox(styles, ctx, column, "muted", "No results for “" .. search.query .. "”."),
			styles.messageBoxPad * 2 + styles.detailLineHeight
	end

	local children = {}
	for _, item in ipairs(search.items) do
		local isPlaylist = item.kind == "playlist"
		local subtitle = type(item.channel) == "string" and item.channel or ""
		local rowChildren = {
			thumbnailBox(app, service, item.id, styles.resultThumbW, styles.resultThumbH)
		}
		rowChildren[#rowChildren + 1] = div():style(isPlaylist and styles.resultText or styles.resultVideoText):children({
			text(type(item.title) == "string" and item.title or ""):style(isPlaylist and styles.resultTitle or styles.resultVideoTitle),
			text(subtitle):style(isPlaylist and styles.resultSubtitle or styles.resultVideoSubtitle)
		})
		if isPlaylist then
			local countText = type(item.videoCount) == "number" and byteFormat.count(item.videoCount, "video") or ""
			rowChildren[#rowChildren + 1] = text(countText):style(styles.resultCount)
			if not ctx.mobile then
				rowChildren[#rowChildren + 1] = ui.icon(ctx, {
					name = "chevronRight",
					size = ctx:px(16),
					colour = ctx:color("faint")
				})
			end
			local row = div():style(styles.resultRow):hover(styles.resultRowHover)
				:onClick({ type = "ytdl:openPlaylist", custom = true, input = item.id })
				:children(rowChildren)
			children[#children + 1] = row
		else
			local duration = type(item.duration) == "number" and byteFormat.clock(item.duration) or ""
			rowChildren[#rowChildren + 1] = text(duration):style(styles.resultMeta)
			local stateOfItem = service ~= nil and service:downloadState(item.id, "video") or nil
			local downloadMessage = {
				type = "ytdl:enqueue",
				custom = true,
				input = meta.videoUrl(item.id) or "",
				format = state.format
			}
			if stateOfItem == nil then
				rowChildren[#rowChildren + 1] = ui.button(ctx, {
					label = "Download",
					onClick = downloadMessage,
					height = ctx:px(28),
					width = styles.resultButtonWidth
				})
				local row = div():style(styles.resultRow):hover(styles.resultRowHover)
					:onClick(downloadMessage):children(rowChildren)
				children[#children + 1] = row
			else
				rowChildren[#rowChildren + 1] = div():style(styles.resultInactiveButton):children({
					text(downloadButtonLabel(stateOfItem)):style(styles.resultInactiveLabel)
				})
				local row = div():style(styles.resultRow):children(rowChildren)
				children[#children + 1] = row
			end
		end
	end

	local listPad = ctx:px(8)
	local rowGap = ctx:px(4)
	local listHeight = listPad * 2
		+ #search.items * styles.resultRowHeight
		+ math.max(0, #search.items - 1) * rowGap
	local list = div():style(
		sty()
			:column():w(column):h(listHeight):pad(listPad - ctx:px(BORDER)):gap(rowGap):radius(ctx:radius("md"))
			:bg(ctx:color("surface")):border(ctx:px(BORDER), ctx:color("border"))
	):children(children)

	local blocks = { list }
	local heights = { listHeight }
	if search.continuation ~= nil then
		local more = div():style(styles.moreRow):children({
			ui.button(ctx, {
				label = "More results",
				onClick = SEARCH_MORE,
				height = ctx:px(32),
				width = ctx:px(140)
			})
		})
		blocks[#blocks + 1] = more
		heights[#heights + 1] = styles.moreRowHeight
	end
	local h = 0
	for _, height in ipairs(heights) do h = h + height end
	h += ctx:px(8) * (#blocks - 1)
	local container = div():style(sty():column():w(column):h(h):gap(ctx:px(8))):children(blocks)
	return container, h
end

---@param styles beat.ytdl.PageStyles
---@param app beat.App
---@param ctx beat.ui.Context
---@param service beat.ytdl.DownloadsService
---@param preview beat.ytdl.PreviewState
---@param state beat.ytdl.PageState
---@param column number
---@return wonderland.Element
---@return number
local function previewView(styles, app, ctx, service, preview, state, column)
	local backButton = ui.button(ctx, {
		label = "Back",
		icon = "chevronLeft",
		onClick = BACK_TO_RESULTS,
		variant = "quiet",
		height = ctx:px(30),
		width = ctx:px(88)
	})
	local backRow = div():style(styles.previewBackRow):children({ backButton })
	local blocks = { backRow }
	local heights = { styles.previewBackHeight }

	if preview.error ~= nil then
		local box, boxHeight = messageBox(styles, ctx, column, "danger", preview.error)
		blocks[#blocks + 1] = box
		heights[#heights + 1] = boxHeight
	elseif preview.loading then
		local box, boxHeight = messageBox(styles, ctx, column, "muted", "Loading playlist…")
		blocks[#blocks + 1] = box
		heights[#heights + 1] = boxHeight
	else
		local playlist = preview.playlist
		if playlist == nil then
			local box, boxHeight = messageBox(styles, ctx, column, "muted", "Loading playlist…")
			blocks[#blocks + 1] = box
			heights[#heights + 1] = boxHeight
		else
		local items = playlist.items or {}
		local header = div():style(sty():row():w(column):h(styles.previewHeaderHeight):gap(ctx:px(12)):align("center")):children({
			thumbnailBox(app, service, playlist.id, styles.previewThumbW, styles.previewThumbH),
			div():style(styles.previewText):children({
				text(type(playlist.title) == "string" and playlist.title or ""):style(styles.previewTitle),
				text(type(playlist.channel) == "string" and playlist.channel or ""):style(styles.previewSubtitle),
				text(byteFormat.count(#items, "video")):style(styles.previewCount)
			})
		})
		blocks[#blocks + 1] = header
		heights[#heights + 1] = styles.previewHeaderHeight

		local listPad = ctx:px(8)
		local rowGap = ctx:px(2)
		local trackRows = {}
		local selectedCount = 0
		local selectable = 0
		for at, item in ipairs(items) do
			local index = type(item.index) == "number" and item.index or at
			local unplayable = service:unplayable(item.id)
			local row
			if unplayable ~= nil then
				-- Not downloadable: no box to tick, no hover, and the reason where the duration was.
				row = div():style(styles.trackRow):children({
					div():style(styles.trackTargetDisabled):children({ div():style(styles.trackBoxDisabled) }),
					text(tostring(index)):style(styles.trackIndex),
					thumbnailBox(app, service, item.id, styles.trackThumbW, styles.trackThumbH),
					div():style(sty():column():w(styles.trackTextWidthMuted):h(ctx:px(34)):justify("center")):children({
						text(type(item.title) == "string" and item.title or ""):style(styles.trackTitleMuted),
						text(type(item.channel) == "string" and item.channel or ""):style(styles.trackSubtitleMuted)
					}),
					div():style(styles.trackStatusBox):children({ (pill(app, ctx, styles, UNPLAYABLE_LABELS[unplayable], "muted")) })
				})
			else
				selectable = selectable + 1
				local checked = preview.selected[at] == true
				if checked then selectedCount = selectedCount + 1 end
				row = div():style(styles.trackRow):hover(styles.trackRowHover):children({
					ui.checkbox(ctx, {
						checked = checked,
						onClick = { type = "ytdl:toggleTrack", custom = true, index = at },
						size = styles.trackCheckboxSize,
						target = styles.trackCheckboxTarget
					}),
					text(tostring(index)):style(styles.trackIndex),
					thumbnailBox(app, service, item.id, styles.trackThumbW, styles.trackThumbH),
					div():style(sty():column():w(styles.trackTextWidth):h(ctx:px(34)):justify("center")):children({
						text(type(item.title) == "string" and item.title or ""):style(styles.trackTitle),
						text(type(item.channel) == "string" and item.channel or ""):style(styles.trackSubtitle)
					}),
					text(type(item.duration) == "number" and byteFormat.clock(item.duration) or ""):style(styles.trackDuration)
				})
			end
			trackRows[#trackRows + 1] = row
		end
		local listHeight = listPad * 2 + #items * styles.trackRowHeight + math.max(0, #items - 1) * rowGap
		local list = div():style(
			sty()
				:column():w(column):h(listHeight):pad(listPad - ctx:px(BORDER)):gap(rowGap):radius(ctx:radius("md"))
				:bg(ctx:color("surface")):border(ctx:px(BORDER), ctx:color("border"))
		):children(trackRows)
		blocks[#blocks + 1] = list
		heights[#heights + 1] = listHeight

		local allSelected = selectedCount == selectable and selectable > 0
		local selectMessage = {
			type = "ytdl:selectAll",
			custom = true,
			value = not allSelected
		}
		local selectedText = selectedCount .. " of " .. tostring(selectable) .. " selected"
		local downloadMessage = {
			type = "ytdl:downloadPlaylist",
			custom = true,
			format = state.format
		}
		local downloadButton
		local playlistState = service:downloadState(playlist.id, "playlist")
		if playlistState == nil and selectedCount > 0 then
			downloadButton = ui.button(ctx, {
				label = "Download album",
				onClick = downloadMessage,
				variant = "primary",
				height = ctx:px(36),
				width = styles.previewDownloadWidth
			})
		else
			local label = playlistState ~= nil and downloadButtonLabel(playlistState) or "Download album"
			downloadButton = div():style(styles.disabledButton):children({
				text(label):style(styles.disabledLabel)
			})
		end
		local actions = div():style(styles.previewActions):children({
			div():style(sty():row():h(styles.previewActionsHeight):gap(ctx:px(10)):align("center")):children({
				ui.button(ctx, {
					label = allSelected and "Clear selection" or "Select all",
					onClick = selectMessage,
					variant = "quiet",
					height = ctx:px(28),
					width = styles.previewSelectButtonWidth
				}),
				text(selectedText):style(
					sty():w(styles.previewSelectedWidth):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis()
				)
			}),
			downloadButton
		})
		blocks[#blocks + 1] = actions
		heights[#heights + 1] = styles.previewActionsHeight
		end
	end

	local height = 0
	for _, blockHeight in ipairs(heights) do height = height + blockHeight end
	local gap = styles.gap
	height += gap * (#blocks - 1)
	local container = div():style(sty():column():w(column):h(height):gap(gap)):children(blocks)
	return container, height
end

---@param styles beat.ytdl.PageStyles
---@param app beat.App
---@param ctx beat.ui.Context
---@param service beat.ytdl.DownloadsService?
---@param column number
---@return wonderland.Element
---@return number
local function downloadsView(styles, app, ctx, service, column)
	local jobs = service ~= nil and service.jobs or {}
	local finishedCount = 0
	for _, job in ipairs(jobs) do
		local status = job.status
		if status == "done" or status == "cancelled" or status == "error" then finishedCount += 1 end
	end
	local headChildren = {
		text("Downloads"):style(styles.downloadsTitle)
	}
	if finishedCount > 0 then
		headChildren[#headChildren + 1] = ui.button(ctx, {
			label = "Clear finished",
			onClick = CLEAR,
			variant = "quiet",
			height = ctx:px(28),
			width = styles.clearWidth
		})
	end
	local head = div():style(styles.downloadsHead):children(headChildren)

	local blocks = { head }
	local heights = { styles.downloadsHeadHeight }

	if #jobs == 0 then
		blocks[#blocks + 1] = div():style(styles.emptyBox):children({
			text("No downloads yet."):style(styles.emptyText)
		})
		heights[#heights + 1] = styles.emptyHeight
	else
		local hasBrainz = app.registry:hasPlugin("musicbrainz")
		local panelPad = styles.jobPanelPad
		local panelGap = styles.jobPanelGap
		for at = #jobs, 1, -1 do
			local job = jobs[at]
			local cancelable = job.status == "queued" or job.status == "starting" or job.status == "downloading"
			local finished = job.status == "done" or job.status == "cancelled" or job.status == "error"
			local detailText = job.detail or ""
			-- The format a queued video will use is not worth a line of its own.
			if detailText == job.statusText or detailText == formatmenu.names[job.container] then detailText = "" end
			local detailLines = 1
			local detailWidth = column - panelPad * 2
			local detailStyle = styles.jobDetail
			if job.status == "error" then
				detailText, detailLines = wrapMessage(detailText, styles.detailSize, detailWidth)
				detailStyle = ctx:s():w(detailWidth):h(styles.detailLineHeight * detailLines):text(styles.detailSize):fg(ctx:color("danger"))
			end
			local detailHeight = detailText ~= "" and styles.detailLineHeight * detailLines or 0

			local statusStyle = styles.jobStatus.muted
			if job.status == "done" then
				statusStyle = styles.jobStatus.success
			elseif job.status == "error" then
				statusStyle = styles.jobStatus.danger
			end
			-- The status takes the room its text needs, and the title the rest of the line.
			local statusWidth = math.ceil(
				textWidth.width(app, job.statusText, statusStyle) or measure.estimate(job.statusText, styles.detailSize, 0.55)
			)
			local statusChildren = { text(job.statusText):style(statusStyle) }
			if cancelable then
				statusWidth += styles.jobStatusGap + styles.jobCancelWidth
				statusChildren[#statusChildren + 1] = ui.button(ctx, {
					label = "Cancel",
					onClick = job.cancelMessage,
					variant = "quiet",
					height = ctx:px(24),
					width = styles.jobCancelWidth
				})
			elseif finished then
				statusWidth += styles.jobStatusGap + styles.jobDismissSize
				statusChildren[#statusChildren + 1] = ui.iconButton(ctx, {
					name = "close",
					size = styles.jobDismissSize,
					onClick = job.dismissMessage
				})
			end
			local statusRowStyle = styles.jobStatusRow[statusWidth]
			if statusRowStyle == nil then
				statusRowStyle = sty():row():w(statusWidth):h(styles.jobTopHeight):gap(styles.jobStatusGap):align("center"):justify("end")
				styles.jobStatusRow[statusWidth] = statusRowStyle
			end
			local statusRow = div():style(statusRowStyle):children(statusChildren)
			local titleWidth = math.max(ctx:px(60), detailWidth - statusWidth - panelGap)
			local titleStyle = styles.jobTitle[titleWidth]
			if titleStyle == nil then
				titleStyle = ctx:s():w(titleWidth):text(ctx:type("base")):weight("semibold"):fg(ctx:color("text")):ellipsis()
				styles.jobTitle[titleWidth] = titleStyle
			end
			-- The title alone, with where it came from on a line of its own: the label joins the
			-- artist and title, which the card lays out instead.
			local title = job.title ~= nil and job.title ~= "" and job.title or job.label
			local source = job.author
			if source == nil or source == "" then source = job.artist end
			-- A video queued from a search result has no metadata until its worker starts; the
			-- result it came from already knows its title and channel.
			if (job.title == nil or job.title == "") and job.videoId ~= nil and service ~= nil then
				for _, item in ipairs(service.search.items) do
					if item.id == job.videoId then
						if type(item.title) == "string" and item.title ~= "" then title = item.title end
						if (source == nil or source == "") and type(item.channel) == "string" then source = item.channel end
						break
					end
				end
			end
			local top = div():style(styles.jobTopRow):children({
				text(title):style(titleStyle),
				statusRow
			})

			local head = top
			local headHeight = styles.jobTopHeight
			if source == title then source = nil end
			if (source ~= nil and source ~= "") or job.resumed == true then
				local sourceChildren = {}
				local sourceWidth = detailWidth
				if job.resumed == true then
					local badge, badgeWidth = pill(app, ctx, styles, "Resumed", "muted")
					sourceWidth -= badgeWidth + ctx:px(8)
					sourceChildren[2] = badge
				end
				sourceChildren[1] = text(source or ""):style(
					faceOfWidth(ctx, styles.jobSource, math.max(0, sourceWidth), "muted", styles.detailSize)
				)
				headHeight += styles.detailLineHeight
				head = div():style(sty():column():w(detailWidth):h(headHeight)):children({
					top,
					div():style(styles.jobSourceRow):children(sourceChildren)
				})
			end
			local panelChildren = { head }
			local contentHeight = headHeight
			if detailHeight > 0 then
				panelChildren[#panelChildren + 1] = text(detailText):style(detailStyle)
				contentHeight += panelGap + detailHeight
			end
			local problems = job.problems
			if problems ~= nil then
				local rows = {}
				local rowsHeight = 0
				for problemAt, problem in ipairs(problems) do
					if problemAt > PROBLEM_LINES then break end
					local failed = problem.kind == "failed"
					local reason, reasonWidth = pill(app, ctx, styles, reasonLabel(problem.reason), failed and "danger" or "muted")
					local markerGap = ctx:px(10)
					local titleWidth = math.max(0, detailWidth - ctx:px(8) - reasonWidth - markerGap * 2)
					rows[#rows + 1] = div():style(styles.problemRow):children({
						div():style(failed and styles.problemMarkerFailed or styles.problemMarkerSkipped),
						text(problem.title):style(faceOfWidth(ctx, styles.problemTitle, titleWidth, "text", styles.detailSize)),
						reason
					})
					rowsHeight += styles.problemRowHeight
				end
				if #problems > PROBLEM_LINES then
					rows[#rows + 1] = text(tostring(#problems - PROBLEM_LINES) .. " more"):style(styles.problemMore)
					rowsHeight += styles.detailLineHeight
				end
				rowsHeight += styles.problemGap * (#rows - 1)
				panelChildren[#panelChildren + 1] = div():style(sty():column():w(detailWidth):h(rowsHeight):gap(styles.problemGap)):children(rows)
				contentHeight += panelGap + rowsHeight
			end

			local barValue
			local indeterminate = false
			local tone = "accent"
			if job.status == "done" then
				barValue = 1
				tone = "success"
			elseif job.status == "error" then
				barValue = 0
				tone = "danger"
			elseif job.status == "cancelled" then
				barValue = 0
			elseif job.status == "downloading" or job.status == "cancelling" then
				if type(job.fraction) == "number" then
					barValue = job.fraction
				else
					barValue = byteFormat.fraction(job.received, job.total)
					indeterminate = barValue == nil
				end
			elseif job.status == "starting" or job.status == "adding" then
				indeterminate = true
			end
			panelChildren[#panelChildren + 1] = ui.progressBar(ctx, {
				value = barValue,
				indeterminate = indeterminate,
				width = column - panelPad * 2,
				height = ctx:px(4),
				tone = tone
			})
			contentHeight += panelGap + ctx:px(4)

			local canAgain = service ~= nil and service:canDownloadAgain(job) == true
			if (job.status == "done" and job.albumId ~= nil) or canAgain then
				local specs = {}
				if job.status == "done" and job.albumId ~= nil then
					if hasBrainz then
						specs[#specs + 1] = {
							label = "Match on MusicBrainz",
							icon = "search",
							onClick = { type = "ytdl:matchAlbum", custom = true, albumId = job.albumId },
							height = ctx:px(28),
							width = styles.jobMatchWidth
						}
					end
					specs[#specs + 1] = {
						label = "Open album",
						onClick = { type = "navigate", page = { kind = "album", id = job.albumId } },
						height = ctx:px(28),
						width = styles.jobOpenWidth
					}
				end
				if canAgain then
					specs[#specs + 1] = {
						label = "Download again",
						onClick = job.downloadAgainMessage,
						height = ctx:px(28),
						width = styles.jobAgainWidth
					}
				end
				local gap = ctx:px(8)
				local total = 0
				for _, spec in ipairs(specs) do total = total + spec.width end
				local available = detailWidth - gap * (#specs - 1)
				local scale = total > available and total > 0 and available / total or 1
				local buttons = {}
				for _, spec in ipairs(specs) do
					buttons[#buttons + 1] = ui.button(ctx, {
						label = spec.label,
						icon = spec.icon,
						onClick = spec.onClick,
						height = spec.height,
						width = math.floor(spec.width * scale)
					})
				end
				local actions = div():style(styles.jobActions):children(buttons)
				panelChildren[#panelChildren + 1] = actions
				contentHeight += panelGap + styles.jobActionsHeight
			end

			local panelHeight = panelPad * 2 + contentHeight
			local panel = div():style(
				sty()
					:column():w(column):h(panelHeight):pad(panelPad - ctx:px(BORDER)):gap(panelGap):radius(ctx:radius("md"))
					:bg(ctx:color("surface")):border(ctx:px(BORDER), ctx:color("border"))
			):children(panelChildren)
			blocks[#blocks + 1] = panel
			heights[#heights + 1] = panelHeight
		end
	end

	local height = 0
	for _, blockHeight in ipairs(heights) do height = height + blockHeight end
	local gap = ctx:px(8)
	height += gap * (#blocks - 1)
	local container = div():style(sty():column():w(column):h(height):gap(gap)):children(blocks)
	return container, height
end

---@param app beat.App
---@param pageInstance beat.PageInstance<beat.ytdl.PageState>
---@param window wonderland.RenderWindow
---@return wonderland.Element
function page.view(app, pageInstance, window)
	local state = pageInstance.state
	local ctx = app:ui(window)
	-- As wide as the app's own pages, from the same edge.
	local column = math.max(ctx:px(240), ctx.contentWidth)
	local styles = cache.of(ctx, buildStyles, "ytdlPage", column, ctx.mobile)
	local service = downloads.instance
	local gap = styles.gap

	local elements = {}
	local heights = {}
	---@param element wonderland.Element
	---@param height number
	local function add(element, height)
		elements[#elements + 1] = element
		heights[#heights + 1] = height
	end

	state.formatAnchor = formatAnchor(app, ctx, styles, column, pageInstance.kind)
	add(headerView(styles, ctx, state, column, app:overlay("ytdl:formatMenu") ~= nil), styles.headerHeight)
	local controls, controlsHeight = searchControlsView(styles, app, ctx, service, column)
	add(controls, controlsHeight)

	local content, contentHeight
	if service ~= nil and service.preview ~= nil then
		content, contentHeight = previewView(styles, app, ctx, service, service.preview, state, column)
	else
		content, contentHeight = searchContentView(styles, app, ctx, service, state, column)
	end
	add(content, contentHeight)

	local downloadsElement, downloadsHeight = downloadsView(styles, app, ctx, service, column)
	add(downloadsElement, downloadsHeight)

	local totalHeight = 0
	for _, height in ipairs(heights) do totalHeight = totalHeight + height end
	totalHeight += gap * (#elements - 1)
	local body = div():style(sty():column():w(column):h(totalHeight):gap(gap)):children(elements)
	app.services.scroll:setLimit(pageInstance.kind, math.max(0, totalHeight + ctx:space(20) + ctx:space(32) - ctx.contentHeight))
	return body
end

return page
