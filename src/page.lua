-- The downloads page: a box for pasting one or more YouTube links, a format choice, and the
-- queue with progress, cancel and errors. The service owns the queue; this page only edits its
-- draft and sends messages.
local wonderland = require("wonderland")
local ui = require("beat-ui")
local cache = require("beat-ui.cache")
local measure = require("beat-ui.measure")
local url = require("beat-ytdl.url")
local byteFormat = require("beat-ytdl.format")
local downloads = require("beat-ytdl.downloads")

local div, text, sty = wonderland.div, wonderland.text, wonderland.sty

---@class beat.ytdl.UrlMessage: beat.MessageFields
---@field type "ytdl:url"
---@field custom true
---@field value string

---@class beat.ytdl.FormatMessage: beat.MessageFields
---@field type "ytdl:format"
---@field custom true
---@field format "webm"|"m4a"

---@class beat.ytdl.SubmitMessage: beat.MessageFields
---@field type "ytdl:submit"
---@field custom true

---@class beat.ytdl.PageState: beat.PageState
---@field draft string
---@field format "webm"|"m4a"
---@field error string?

---@class beat.ytdl.PageHandlers
---@field input fun(value: string): beat.ytdl.UrlMessage
---@field submit fun(): beat.ytdl.SubmitMessage

---@type beat.ytdl.SubmitMessage
local SUBMIT = { type = "ytdl:submit", custom = true }
---@type beat.ytdl.FormatMessage
local CHOOSE_OPUS = { type = "ytdl:format", custom = true, format = "webm" }
---@type beat.ytdl.FormatMessage
local CHOOSE_AAC = { type = "ytdl:format", custom = true, format = "m4a" }
---@type beat.ytdl.ClearMessage
local CLEAR = { type = "ytdl:clear", custom = true }

---@type beat.ytdl.DownloadStatus[]
local EMPTY_JOBS = {}

---@param value string
---@return beat.ytdl.UrlMessage
local function typedUrl(value)
	return { type = "ytdl:url", custom = true, value = value }
end

---@return beat.ytdl.SubmitMessage
local function submitDraft()
	return SUBMIT
end

---@type beat.ytdl.PageHandlers
local PAGE_HANDLERS = { input = typedUrl, submit = submitDraft }

---@param message beat.AnyMessage
---@return message is beat.ytdl.UrlMessage
local function isUrl(message)
	return message.type == "ytdl:url"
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

---@class beat.ytdl.PageStyles
---@field header wonderland.StyleBuilder
---@field title wonderland.StyleBuilder
---@field copy wonderland.StyleBuilder
---@field form wonderland.StyleBuilder
---@field inputRow wonderland.StyleBuilder
---@field formatRow wonderland.StyleBuilder
---@field formatLabel wonderland.StyleBuilder
---@field error wonderland.StyleBuilder
---@field listHead wonderland.StyleBuilder
---@field listTitle wonderland.StyleBuilder
---@field rowTop wonderland.StyleBuilder
---@field label wonderland.StyleBuilder
---@field labelWide wonderland.StyleBuilder
---@field status wonderland.StyleBuilder
---@field statusDone wonderland.StyleBuilder
---@field statusError wonderland.StyleBuilder
---@field detail wonderland.StyleBuilder
---@field empty wonderland.StyleBuilder
---@field emptyText wonderland.StyleBuilder
---@field inner number
---@field detailSize number
---@field detailHeight number
---@field panelChrome number
---@field fieldWidth number
---@field formatLabelWidth number
---@field formatButtonWidth number
---@field statusWidth number
---@field buttonWidth number
---@field headerHeight number
---@field formHeight number

local INPUT_HEIGHT = 38
local FORMAT_HEIGHT = 36

---@param ctx beat.ui.Context
---@param column number
---@param gap number
---@return beat.ytdl.PageStyles
local function buildStyles(ctx, column, gap)
	local theme = ctx.theme
	local pad = ctx:px(12)
	local inner = column - pad * 2
	local statusWidth = ctx:px(110)
	local buttonWidth = ctx:px(76)
	local labelWidth = inner - statusWidth - ctx:px(8)
	local labelWidthWithButton = labelWidth - buttonWidth - ctx:px(8)
	local formatLabelWidth = ctx:px(70)
	local formatButtonWidth = ctx:px(132)
	local fieldWidth = column - ctx:px(120) - ctx:px(8)
	local detailSize = ctx:type("sm")
	local detailHeight = math.floor(detailSize * 1.4)
	local errorHeight = detailHeight
	local titleHeight = math.floor(ctx:type("xxl") * 1.25)
	local copyHeight = detailHeight
	local headerHeight = titleHeight + ctx:space(4) + copyHeight
	local formHeight = ctx:px(INPUT_HEIGHT) + ctx:px(8) + errorHeight + ctx:px(8) + ctx:px(FORMAT_HEIGHT)
	local panelChrome = ctx:px(24) + ctx:px(26) + ctx:px(4) + ctx:px(12)
	return {
		headerHeight = headerHeight,
		formHeight = formHeight,
		inner = inner,
		detailSize = detailSize,
		detailHeight = detailHeight,
		panelChrome = panelChrome,
		header = sty():w(column):h(headerHeight):column():gap(ctx:space(4)),
		title = ctx:s():w(column):h(titleHeight):text(ctx:type("xxl")):weight("bold"):fg(ctx:color("text")):ellipsis(),
		copy = ctx:s():w(column):h(copyHeight):text(ctx:type("sm")):fg(ctx:color("muted")):ellipsis(),
		form = sty():w(column):h(formHeight):column():gap(ctx:px(8)),
		inputRow = sty():row():w(column):h(ctx:px(INPUT_HEIGHT)):gap(ctx:px(8)):align("center"),
		formatRow = sty():row():w(column):h(ctx:px(FORMAT_HEIGHT)):gap(ctx:px(8)):align("center"),
		formatLabel = ctx:s():w(formatLabelWidth):text(ctx:type("sm")):fg(ctx:color("muted")),
		error = ctx:s():w(column):h(errorHeight):text(ctx:type("sm")):fg(ctx:color("danger")):ellipsis(),
		listHead = sty():row():w(column):h(ctx:px(30)):align("center"):justify("space-between"),
		listTitle = ctx:s():text(ctx:type("lg")):weight("semibold"):fg(ctx:color("text")),
		rowTop = sty():row():w(inner):h(ctx:px(26)):gap(ctx:px(8)):align("center"),
		label = ctx:s():w(labelWidthWithButton):text(ctx:type("sm")):weight("medium"):fg(ctx:color("text")):ellipsis(),
		labelWide = ctx:s():w(labelWidth):text(ctx:type("sm")):weight("medium"):fg(ctx:color("text")):ellipsis(),
		status = ctx:s():w(statusWidth):text(ctx:type("xs")):fg(ctx:color("muted")):ellipsis(),
		statusDone = ctx:s():w(statusWidth):text(ctx:type("xs")):fg(ctx:color("success")):ellipsis(),
		statusError = ctx:s():w(statusWidth):text(ctx:type("xs")):fg(ctx:color("danger")):ellipsis(),
		detail = ctx:s():w(inner):h(detailHeight):text(detailSize):fg(ctx:color("muted")):ellipsis(),
		empty = sty():row():w(column):h(ctx:px(56)):align("center"):justify("center"):radius(ctx:radius("md")):bg(ctx:color("surface")),
		emptyText = ctx:s():text(ctx:type("sm")):fg(ctx:color("faint")),
		fieldWidth = fieldWidth,
		formatLabelWidth = formatLabelWidth,
		formatButtonWidth = formatButtonWidth,
		statusWidth = statusWidth,
		buttonWidth = buttonWidth
	}
end

---@param ctx beat.ui.Context
---@param column number
---@param height number
---@return wonderland.StyleBuilder
local function panelStyle(ctx, column, height)
	return sty():w(column):h(height):column():pad(ctx:px(12)):gap(ctx:px(6)):radius(ctx:radius("md"))
		:bg(ctx:color("surface")):border(ctx:px(1), ctx:color("border"))
end

---@param ctx beat.ui.Context
---@param inner number
---@param height number
---@return wonderland.StyleBuilder
local function errorDetailStyle(ctx, inner, height)
	return ctx:s():w(inner):h(height):text(ctx:type("sm")):fg(ctx:color("danger"))
end

---@type table<string, { text: string, lines: number }>
local wrappedMessages = {}
local wrappedCount = 0

--- Breaks an error message into explicit lines that fit `width`: Wonderland draws the lines it is
--- given and breaks none itself, and the whole message has to remain readable. A long path is cut
--- at a UTF-8 code point where no space or separator fits.
---@param value string
---@param size number
---@param width number
---@return string text
---@return number lines
local function wrapMessage(value, size, width)
	local key = width .. ":" .. size .. ":" .. value
	local known = wrappedMessages[key]
	if known ~= nil then return known.text, known.lines end

	---@param text string
	---@return string
	local function trimmed(text)
		return (text:gsub(" +$", ""))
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
					local step = byte < 0x80 and 1 or byte < 0xE0 and 2 or byte < 0xF0 and 3 or 4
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
	if wrappedCount >= 64 then wrappedMessages, wrappedCount = {}, 0 end
	wrappedMessages[key], wrappedCount = result, wrappedCount + 1
	return result.text, result.lines
end

---@type beat.PageSurface
local page = {}

---@param app beat.App
---@return beat.ytdl.PageState
function page.new(app)
	local values = app.services.settings:plugin("ytdl")
	---@type "webm"|"m4a"
	local formatValue = values.format == "webm" and "webm" or "m4a"
	return { draft = "", format = formatValue, error = nil }
end

---@param app beat.App
---@param pageInstance beat.PageInstance<beat.ytdl.PageState>
---@param message beat.AnyMessage
---@return boolean?
function page.update(app, pageInstance, message)
	local state = pageInstance.state
	if isUrl(message) then
		state.draft = message.value
		state.error = nil
	elseif isFormat(message) then
		state.format = message.format
	elseif isSubmit(message) then
		local links, invalid = url.parseList(state.draft)
		if #invalid > 0 then
			state.error = "Not a YouTube link: " .. invalid[1]
		elseif #links == 0 then
			state.error = "Paste a YouTube link to download"
		else
			local input = state.draft
			local formatValue = state.format
			state.error = nil
			state.draft = ""
			---@type beat.ytdl.EnqueueMessage
			local enqueue = { type = "ytdl:enqueue", custom = true, input = input, format = formatValue }
			app:act(enqueue)
		end
	else
		return false
	end
	app:refresh()
	return true
end

---@param app beat.App
---@param pageInstance beat.PageInstance<beat.ytdl.PageState>
---@param window wonderland.RenderWindow
---@return wonderland.Element
function page.view(app, pageInstance, window)
	local state = pageInstance.state
	local ctx = app:ui(window)
	local column = math.max(ctx:px(240), math.min(ctx.contentWidth, ctx:px(760)))
	local gap = ctx:px(16)
	local styles = cache.of(ctx, buildStyles, "ytdlPage", column, gap)
	local service = downloads.instance
	local jobs = service ~= nil and service.jobs or EMPTY_JOBS


	local header = div():style(styles.header):children({
		text("YouTube downloads"):style(styles.title),
		text("Paste one or more YouTube links. Files land in your music folder under the subfolder in settings."):style(styles.copy)
	})

	local formatButtons = {
		ui.button(ctx, {
			label = "Opus (webm)",
			onClick = CHOOSE_OPUS,
			variant = state.format == "webm" and "primary" or "secondary",
			height = ctx:px(32),
			width = styles.formatButtonWidth
		}),
		ui.button(ctx, {
			label = "AAC (m4a)",
			onClick = CHOOSE_AAC,
			variant = state.format == "m4a" and "primary" or "secondary",
			height = ctx:px(32),
			width = styles.formatButtonWidth
		})
	}
	local formChildren = {
		div():style(styles.inputRow):children({
			ui.field(ctx, {
				name = "ytdl:url",
				value = state.draft,
				placeholder = "https://youtu.be/…",
				oninput = PAGE_HANDLERS.input,
				onsubmit = PAGE_HANDLERS.submit,
				width = styles.fieldWidth
			}),
			ui.button(ctx, {
				label = "Download",
				onClick = SUBMIT,
				variant = "primary",
				height = ctx:px(36),
				width = ctx:px(120)
			})
		})
	}
	formChildren[#formChildren + 1] = text(state.error or ""):style(styles.error)
	formChildren[#formChildren + 1] = div():style(styles.formatRow):children({
		text("Format"):style(styles.formatLabel),
		formatButtons[1],
		formatButtons[2]
	})
	local form = div():style(styles.form):children(formChildren)

	local finishedCount = 0
	for at = 1, #jobs do
		local status = jobs[at].status
		if status == "done" or status == "cancelled" or status == "error" then
			finishedCount += 1
		end
	end
	local listHeadChildren = {
		text("Downloads"):style(styles.listTitle)
	}
	if finishedCount > 0 then
		listHeadChildren[#listHeadChildren + 1] = ui.button(ctx, {
			label = "Clear finished",
			onClick = CLEAR,
			variant = "quiet",
			height = ctx:px(28),
			width = ctx:px(120)
		})
	end
	local listHead = div():style(styles.listHead):children(listHeadChildren)

	local children = { header, form, listHead }
	local sum = styles.headerHeight + styles.formHeight + ctx:px(30)

	if #jobs == 0 then
		children[#children + 1] = div():style(styles.empty):children({
			text("No downloads yet."):style(styles.emptyText)
		})
		sum += 56
	else
		-- Newest first: the job someone just started is at the top of the list.
		for at = #jobs, 1, -1 do
			local job = jobs[at]
			local statusStyle = styles.status
			if job.status == "done" then
				statusStyle = styles.statusDone
			elseif job.status == "error" then
				statusStyle = styles.statusError
			end
			local detailText = job.detail or ""
			local detailLines = 1
			if job.status == "error" then
				detailText, detailLines = wrapMessage(detailText, styles.detailSize, styles.inner)
			end
			local detailHeight = styles.detailHeight * detailLines
			local panelHeight = styles.panelChrome + detailHeight
			local detailStyle = styles.detail
			if job.status == "error" then
				detailStyle = cache.of(ctx, errorDetailStyle, "ytdlErrorDetail", styles.inner, detailHeight)
			end
			local panel = cache.of(ctx, panelStyle, "ytdlPanel", column, panelHeight)

			local cancelable = job.status == "queued" or job.status == "starting" or job.status == "downloading"
			local topChildren = {
				text(job.label):style(cancelable and styles.label or styles.labelWide),
				text(job.statusText):style(statusStyle)
			}
			if cancelable then
				topChildren[#topChildren + 1] = ui.button(ctx, {
					label = "Cancel",
					onClick = job.cancelMessage,
					variant = "quiet",
					height = ctx:px(26),
					width = styles.buttonWidth
				})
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
				barValue = byteFormat.fraction(job.received, job.total)
				indeterminate = barValue == nil
			elseif job.status == "starting" or job.status == "adding" or job.status == "tagging" then
				indeterminate = true
			end

			children[#children + 1] = div():style(panel):children({
				div():style(styles.rowTop):children(topChildren),
				text(detailText):style(detailStyle),
				ui.progressBar(ctx, {
					value = barValue,
					indeterminate = indeterminate,
					height = ctx:px(4),
					tone = tone
				})
			})
			sum += panelHeight
		end
	end

	local count = #children
	local totalHeight = sum + gap * (count - 1)
	local body = div():style(sty():column():w(column):h(totalHeight)):children(children)
	app.services.scroll:setLimit(app:pageKey(), math.max(0, totalHeight + ctx:space(20) + ctx:space(32) - ctx.contentHeight))

	if ctx.mobile then return body end
	return div():style(sty():row():wrel(1.0):h(totalHeight):justify("center")):children({ body })
end

return page
