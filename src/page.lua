-- The downloads page: one field searches YouTube or takes a pasted link, playlists open into a
-- preview of their tracks before anything downloads, the format control stays compact, and the
-- download queue shows progress, cancel, wrapped errors and finished albums with their library
-- actions.
local wonderland = require("wonderland")
local ui = require("beat-ui")
local cache = require("beat-ui.cache")
local measure = require("beat-ui.measure")
local url = require("beat-ytdl.url")
local byteFormat = require("beat-ytdl.format")
local meta = require("beat-ytdl.meta")
local naming = require("beat-ytdl.naming")
local downloads = require("beat-ytdl.downloads")
local formatmenu = require("beat-ytdl.formatmenu")
local platform = require("beat.platform")

local div, text, sty = wonderland.div, wonderland.text, wonderland.sty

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
---@field copy wonderland.StyleBuilder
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
---@field toolbarInfo wonderland.StyleBuilder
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
---@field previewCopy wonderland.StyleBuilder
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
---@field trackStatus wonderland.StyleBuilder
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
---@field jobLabelWidth number
---@field jobStatusAreaWidth number
---@field jobStatusWidth number
---@field jobCancelWidth number
---@field jobDismissSize number
---@field jobStatusRow wonderland.StyleBuilder
---@field jobStatusRowCancel wonderland.StyleBuilder
---@field jobStatusRowDismiss wonderland.StyleBuilder
---@field jobLabel wonderland.StyleBuilder
---@field jobStatus wonderland.StyleBuilder
---@field jobStatusDone wonderland.StyleBuilder
---@field jobStatusError wonderland.StyleBuilder
---@field jobDetail wonderland.StyleBuilder
---@field jobDetailError wonderland.StyleBuilder
---@field jobProblemFailed wonderland.StyleBuilder
---@field jobProblemSkipped wonderland.StyleBuilder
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
	local copySize = ctx:type("sm")
	local titleHeight = math.floor(titleSize * 1.25)
	local copyHeight = math.floor(copySize * 1.4)
	local formatWidth = ctx:px(160)
	local formatHeight = ctx:px(32)
	local formatPad = ctx:px(10)
	local iconSize = ctx:px(16)
	local formatGap = ctx:px(6)
	local formatLabelWidth = formatWidth - formatPad * 2 - iconSize - formatGap
	local headerTextWidth = math.max(ctx:px(100), column - formatWidth - ctx:px(12))
	local headerTextHeight = titleHeight + ctx:px(4) + copyHeight
	local headerHeight = math.max(headerTextHeight, formatHeight)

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

	local resultThumbW = mobile and ctx:px(96) or ctx:px(128)
	local resultThumbH = mobile and ctx:px(54) or ctx:px(72)
	local resultRowHeight = resultThumbH + ctx:px(16)
	local listPad = ctx:px(8)
	local rowPad = ctx:px(8)
	-- Every list row spans the list's inner width (the padding is inside that width), and its
	-- children share that same inner box: the result, track and download rows all use it.
	local rowWidth = column - listPad * 2
	local rowInner = rowWidth - rowPad * 2
	local resultGap = ctx:px(12)
	local metaWidth = ctx:px(44)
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
	local previewHeaderHeight = previewThumbH
	local previewTextWidth = math.max(ctx:px(100), column - previewThumbW - ctx:px(12))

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
	-- A row that cannot be downloaded says why where its duration would be, which takes more room.
	local trackStatusWidth = mobile and ctx:px(84) or ctx:px(100)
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
	local jobTopHeight = ctx:px(24)
	local statusWidth = ctx:px(120)
	local jobCancelWidth = ctx:px(78)
	local jobDismissSize = ctx:px(24)
	local statusGap = ctx:px(8)
	local jobStatusAreaWidth = statusWidth + statusGap + jobCancelWidth
	local jobLabelWidth = math.max(ctx:px(80), jobInner - jobStatusAreaWidth - jobPanelGap)
	local jobActionsHeight = ctx:px(30)
	local jobMatchWidth = ctx:px(178)
	local jobOpenWidth = ctx:px(98)
	local jobAgainWidth = ctx:px(140)
	local function statusRowStyle(width)
		return sty():row():w(width):h(ctx:px(24)):gap(statusGap):align("center"):justify("end")
	end

	return {
		gap = gap,
		columnWidth = column,
		panelPad = pad,
		panelInner = inner,
		headerHeight = headerHeight,
		headerTextWidth = headerTextWidth,
		title = ctx:s():w(headerTextWidth):h(titleHeight):text(titleSize):weight("bold"):fg(ctx:color("text")):ellipsis(),
		copy = ctx:s():w(headerTextWidth):h(copyHeight):text(copySize):fg(ctx:color("muted")):ellipsis(),
		formatWidth = formatWidth,
		formatHeight = formatHeight,
		formatButton = sty()
			:row():w(formatWidth):h(formatHeight):pad(0, formatPad, 0, formatPad):gap(formatGap):align("center")
			:radius(ctx:radius("sm")):bg(ctx:color("hover")):border(ctx:px(1), ctx:color("border")),
		formatButtonHover = sty()
			:row():w(formatWidth):h(formatHeight):pad(0, formatPad, 0, formatPad):gap(formatGap):align("center")
			:radius(ctx:radius("sm")):bg(ctx:color("active")):border(ctx:px(1), ctx:color("border")),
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
		toolbarInfoWidth = toolbarInfoWidth,
		toolbarInfo = ctx:s():w(toolbarInfoWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end"),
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
		resultMeta = ctx:s():w(metaWidth):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end"),
		resultTrailingWidth = countWidth,
		resultButtonWidth = resultButtonWidth,
		resultInactiveButton = sty()
			:row():w(resultButtonWidth):h(ctx:px(28)):justify("center"):align("center"):radius(ctx:radius("sm"))
			:bg(ctx:color("hover")):border(ctx:px(1), ctx:color("border")),
		resultInactiveLabel = ctx:s():text(mobile and ctx:type("xs") or ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")),
		moreRowHeight = moreRowHeight,
		moreRow = sty():row():w(column):h(moreRowHeight):align("center"):justify("start"),
		previewBackHeight = previewBackHeight,
		previewBackRow = sty():row():w(column):h(previewBackHeight):align("center"):justify("space-between"),
		previewHeaderHeight = previewHeaderHeight,
		previewThumbW = previewThumbW,
		previewThumbH = previewThumbH,
		previewTextWidth = previewTextWidth,
		previewTitle = ctx:s():w(previewTextWidth):h(ctx:px(24)):text(ctx:type("lg")):weight("bold"):fg(ctx:color("text")):ellipsis(),
		previewSubtitle = ctx:s():w(previewTextWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis(),
		previewCopy = ctx:s():w(previewTextWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("faint")):ellipsis(),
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
		trackStatus = ctx:s():w(trackStatusWidth):h(ctx:px(18)):text(ctx:type("xs")):weight("semibold"):fg(ctx:color("muted")):ellipsis():justify("end"),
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
			:bg(ctx:color("hover")):border(ctx:px(1), ctx:color("border")),
		disabledLabel = ctx:s():text(ctx:type("sm")):weight("semibold"):fg(ctx:color("muted")),
		downloadsHeadHeight = downloadsHeadHeight,
		downloadsHead = sty():row():w(column):h(downloadsHeadHeight):align("center"):justify("space-between"),
		downloadsTitle = ctx:s():text(ctx:type("lg")):weight("bold"):fg(ctx:color("text")),
		clearWidth = clearWidth,
		emptyHeight = emptyHeight,
		emptyBox = sty()
			:row():w(column):h(emptyHeight):align("center"):justify("center"):radius(ctx:radius("md"))
			:bg(ctx:color("surface")):border(ctx:px(1), ctx:color("border")),
		emptyText = ctx:s():text(ctx:type("sm")):fg(ctx:color("faint")),
		jobPanelPad = jobPanelPad,
		jobPanelGap = jobPanelGap,
		jobTopHeight = jobTopHeight,
		jobLabelWidth = jobLabelWidth,
		jobStatusAreaWidth = jobStatusAreaWidth,
		jobStatusWidth = statusWidth,
		jobCancelWidth = jobCancelWidth,
		jobDismissSize = jobDismissSize,
		jobStatusRow = statusRowStyle(statusWidth),
		jobStatusRowCancel = statusRowStyle(statusWidth + statusGap + jobCancelWidth),
		jobStatusRowDismiss = statusRowStyle(statusWidth + statusGap + jobDismissSize),
		jobLabel = ctx:s():w(jobLabelWidth):h(ctx:px(22)):text(ctx:type("base")):weight("semibold"):fg(ctx:color("text")):ellipsis(),
		jobStatus = ctx:s():w(statusWidth):text(ctx:type("xs")):fg(ctx:color("muted")):ellipsis():justify("end"),
		jobStatusDone = ctx:s():w(statusWidth):text(ctx:type("xs")):fg(ctx:color("success")):ellipsis():justify("end"),
		jobStatusError = ctx:s():w(statusWidth):text(ctx:type("xs")):fg(ctx:color("danger")):ellipsis():justify("end"),
		jobDetail = ctx:s():w(jobInner):h(detailLineHeight):text(detailSize):fg(ctx:color("muted")):ellipsis(),
		jobDetailError = ctx:s():w(jobInner):h(detailLineHeight):text(detailSize):fg(ctx:color("danger")),
		jobProblemFailed = ctx:s():w(jobInner):h(detailLineHeight):text(detailSize):fg(ctx:color("danger")):ellipsis(),
		jobProblemSkipped = ctx:s():w(jobInner):h(detailLineHeight):text(detailSize):fg(ctx:color("muted")):ellipsis(),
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
---@return beat.ytdl.FormatAnchor
local function formatAnchor(app, ctx, styles, column)
	local theme = ctx.theme
	local screen = platform.screen()
	local inset = screen ~= nil and type(screen.top) == "number" and screen.top or 0
	local pad = ctx.mobile and theme:space(16) or theme:space(32)
	local topbar = ctx.mobile and inset or (theme:px(64) + inset)
	local scroll = app.services.scroll:offset(app:pageKey())
	local columnLeft = ctx.width - pad - (ctx.contentWidth + column) / 2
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
	local textColumn = div():style(sty():column():w(styles.headerTextWidth):h(styles.headerHeight):gap(ctx:px(4)):justify("center"))
		:children({
			text("YouTube"):style(styles.title),
			text(ctx.mobile and "Search or paste a link." or "Search for a song or album, or paste a YouTube link."):style(styles.copy)
		})
	local header = div():style(sty():row():w(column):h(styles.headerHeight):gap(ctx:px(12)):align("center"):justify("space-between"))
		:children({ textColumn, formatButton })
	return header
end

---@param styles beat.ytdl.PageStyles
---@param ctx beat.ui.Context
---@param service beat.ytdl.DownloadsService?
---@param column number
---@return wonderland.Element
---@return number
local function searchControlsView(styles, ctx, service, column)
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

	local toolbar = div():style(styles.toolbar):children({
		div():style(sty():row():h(styles.tabHeight):gap(ctx:px(6)):align("center")):children({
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
		text(infoText):style(styles.toolbarInfo)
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
			:row():w(column):h(height):pad(styles.messageBoxPad):radius(ctx:radius("md"))
			:bg(ctx:color("surface")):border(ctx:px(1), ctx:color("border")):align("center")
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
		local titleWidth = isPlaylist and styles.resultTextWidth or styles.resultVideoTextWidth
		local titleStyle = sty():w(titleWidth):h(ctx:px(20)):text(ctx:type("base")):weight("semibold"):fg(ctx:color("text")):ellipsis()
		local subtitleStyle = sty():w(titleWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis()
		rowChildren[#rowChildren + 1] = div():style(sty():column():w(titleWidth):h(ctx:px(38)):gap(ctx:px(0)):justify("center")):children({
			text(type(item.title) == "string" and item.title or ""):style(titleStyle),
			text(subtitle):style(subtitleStyle)
		})
		if isPlaylist then
			local countText = type(item.videoCount) == "number" and byteFormat.count(item.videoCount, "video") or ""
			rowChildren[#rowChildren + 1] = text(countText):style(
				sty():w(styles.resultTrailingWidth):h(ctx:px(18)):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis():justify("end")
			)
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
			:column():w(column):h(listHeight):pad(listPad):gap(rowGap):radius(ctx:radius("md"))
			:bg(ctx:color("surface")):border(ctx:px(1), ctx:color("border"))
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
			div():style(sty():column():w(styles.previewTextWidth):h(styles.previewHeaderHeight):justify("center")):children({
				text(type(playlist.title) == "string" and playlist.title or ""):style(styles.previewTitle),
				text(type(playlist.channel) == "string" and playlist.channel or ""):style(styles.previewSubtitle),
				text(byteFormat.count(#items, "video")):style(styles.previewCopy)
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
					text(UNPLAYABLE_LABELS[unplayable]):style(styles.trackStatus)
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
				:column():w(column):h(listHeight):pad(listPad):gap(rowGap):radius(ctx:radius("md"))
				:bg(ctx:color("surface")):border(ctx:px(1), ctx:color("border"))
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
			if detailText == job.statusText then detailText = "" end
			local detailLines = 1
			local detailWidth = column - panelPad * 2
			local detailStyle = styles.jobDetail
			if job.status == "error" then
				detailText, detailLines = wrapMessage(detailText, styles.detailSize, detailWidth)
				detailStyle = ctx:s():w(detailWidth):h(styles.detailLineHeight * detailLines):text(styles.detailSize):fg(ctx:color("danger"))
			end
			local detailHeight = detailText ~= "" and styles.detailLineHeight * detailLines or 0

			local statusStyle = styles.jobStatus
			if job.status == "done" then
				statusStyle = styles.jobStatusDone
			elseif job.status == "error" then
				statusStyle = styles.jobStatusError
			end
			local statusChildren = { text(job.statusText):style(statusStyle) }
			local statusRowStyle = styles.jobStatusRow
			if cancelable then
				statusRowStyle = styles.jobStatusRowCancel
				statusChildren[#statusChildren + 1] = ui.button(ctx, {
					label = "Cancel",
					onClick = job.cancelMessage,
					variant = "quiet",
					height = ctx:px(24),
					width = styles.jobCancelWidth
				})
			elseif finished then
				statusRowStyle = styles.jobStatusRowDismiss
				statusChildren[#statusChildren + 1] = ui.iconButton(ctx, {
					name = "close",
					size = styles.jobDismissSize,
					onClick = job.dismissMessage
				})
			end
			local statusRow = div():style(statusRowStyle):children(statusChildren)
			local label = job.label
			if job.resumed == true then label = label .. " · resumed" end
			local top = div():style(
				sty():row():w(column - panelPad * 2):h(styles.jobTopHeight):gap(panelGap):align("center"):justify("space-between")
			):children({
				text(label):style(styles.jobLabel),
				statusRow
			})

			local panelChildren = { top }
			local contentHeight = styles.jobTopHeight
			if detailHeight > 0 then
				panelChildren[#panelChildren + 1] = text(detailText):style(detailStyle)
				contentHeight += panelGap + detailHeight
			end
			local problems = job.problems
			if problems ~= nil then
				local lines = {}
				for problemAt, problem in ipairs(problems) do
					if problemAt > PROBLEM_LINES then break end
					local failed = problem.kind == "failed"
					local line = (failed and "Failed: " or "Skipped: ") .. problem.title .. " — " .. problem.reason
					lines[#lines + 1] = text(line):style(failed and styles.jobProblemFailed or styles.jobProblemSkipped)
				end
				if #problems > PROBLEM_LINES then
					lines[#lines + 1] = text("and " .. tostring(#problems - PROBLEM_LINES) .. " more"):style(styles.jobProblemSkipped)
				end
				local listHeight = styles.detailLineHeight * #lines
				panelChildren[#panelChildren + 1] = div():style(sty():column():w(detailWidth):h(listHeight)):children(lines)
				contentHeight += panelGap + listHeight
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
					:column():w(column):h(panelHeight):pad(panelPad):gap(panelGap):radius(ctx:radius("md"))
					:bg(ctx:color("surface")):border(ctx:px(1), ctx:color("border"))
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
	local column = math.max(ctx:px(240), math.min(ctx.contentWidth, ctx:px(760)))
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

	state.formatAnchor = formatAnchor(app, ctx, styles, column)
	add(headerView(styles, ctx, state, column, app:overlay("ytdl:formatMenu") ~= nil), styles.headerHeight)
	local controls, controlsHeight = searchControlsView(styles, ctx, service, column)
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
	app.services.scroll:setLimit(app:pageKey(), math.max(0, totalHeight + ctx:space(20) + ctx:space(32) - ctx.contentHeight))
	if ctx.mobile then return body end
	return div():style(sty():row():wrel(1.0):h(totalHeight):justify("center")):children({ body })
end

return page
