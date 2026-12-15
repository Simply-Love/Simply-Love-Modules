--[[
ArrowCloud Module for SimplyLove
Inspired and adapted from Kuro's discord leaderboard scraper: https://github.com/pogof/SimplyLove-DiscordLeaderboard
]]

-- Module configuration
local ArrowCloud = {}

-- Constants
local BASE_URL = "https://api.arrowcloud.dance"
local AUTH_CHECK_PATH = "/auth-check"
local DEVICE_LOGIN_START_PATH = "/device-login/start"
local DEVICE_LOGIN_POLL_PATH = "/device-login/poll"
local MODULE_TAG = "[ArrowCloud-SLmodule]"
local ENABLE_PENDING_SCORES = true -- Enable saving failed score submissions for retry when offline
local MAX_PENDING_SCORES = 50      -- Maximum number of pending scores stored per player

-- luacheck: globals GAMESTATE PREFSMAN THEME SL PLAYER_1 PLAYER_2 STATSMAN CRYPTMAN PROFILEMAN IniFile NETWORK IsHumanPlayer FormatPercentScore CalculateExScore GetTimingWindow GetWorstJudgment BinaryToHex clamp Trace ToEnumShortString ivalues MESSAGEMAN FILEMAN SCREENMAN

-- forward declaration so isEligible can reference it
local debugPrint

-- -------------------------------------------------------------------------------------------------
-- Pending score storage for offline retry
-- All pending scores for a player are stored in a single JSONL file (one JSON object per line).
-- Each line contains: {"hash":"...","data":{...}}
-- On successful retry the line is removed; the file is capped at MAX_PENDING_SCORES entries.

local function getPendingScoresPath(player)
  if not player then return nil end
  local playerIndex = (player == PLAYER_1) and 0 or 1
  local profileDir = PROFILEMAN:GetProfileDir(playerIndex)
  if not profileDir or profileDir == "" then
    return nil
  end
  return profileDir .. "ArrowCloudPending.jsonl"
end

-- Forward declaration - will be defined after encodeJson
local savePendingScore

-- Read raw lines from the JSONL file, filtering out blanks.
-- Returns an array of non-empty line strings.
local function readPendingLines(player)
  local path = getPendingScoresPath(player)
  if not path or not FILEMAN:DoesFileExist(path) then
    return {}
  end

  local file = RageFileUtil.CreateRageFile()
  if not file:Open(path, 1) then -- mode 1 = read
    file:destroy()
    return {}
  end

  local content = file:Read()
  file:Close()
  file:destroy()

  if not content or content == "" then return {} end

  local lines = {}
  for line in content:gmatch("[^\n]+") do
    if line ~= "" then
      table.insert(lines, line)
    end
  end
  return lines
end

-- Overwrite the JSONL file with the given array of line strings.
local function writePendingLines(player, lines)
  local path = getPendingScoresPath(player)
  if not path then return false end

  local file = RageFileUtil.CreateRageFile()
  if not file:Open(path, 2) then -- mode 2 = write
    file:destroy()
    return false
  end

  file:Write(table.concat(lines, "\n") .. (#lines > 0 and "\n" or ""))
  file:Close()
  file:destroy()
  return true
end

-- Load all pending scores.
-- Returns array of { lineIndex, data (raw JSON string), hash }
local function loadPendingScores(player)
  local lines = readPendingLines(player)
  local pendingScores = {}

  for i, line in ipairs(lines) do
    -- Each line is a JSON wrapper: {"hash":"...","data":{...}}
    local ok, decoded = pcall(JsonDecode, line)
    if ok and type(decoded) == "table" and decoded.hash and decoded.data then
      -- Re-encode the inner data so we can POST it directly
      table.insert(pendingScores, {
        lineIndex = i,
        data = line,           -- keep the full line for the HTTP body reconstruction
        innerData = decoded.data, -- decoded inner payload (table)
        hash = decoded.hash,
        pendingDate = decoded.pendingDate  -- ISO8601 timestamp of original play
      })
    else
      debugPrint("Skipping malformed pending line " .. i)
    end
  end

  return pendingScores
end

-- Remove a specific pending score by its line index and rewrite the file.
local function removePendingScore(player, lineIndex)
  local lines = readPendingLines(player)
  if lineIndex < 1 or lineIndex > #lines then return false end
  table.remove(lines, lineIndex)
  return writePendingLines(player, lines)
end

-- Count pending scores (number of non-empty lines).
local function countPendingScores(player)
  return #readPendingLines(player)
end

-- Build an ISO 8601 timestamp from ITGMania's time globals (local time).
local function getCurrentTimestamp()
  return string.format("%04d-%02d-%02dT%02d:%02d:%02d",
    Year(), MonthOfYear() + 1, DayOfMonth(), Hour(), Minute(), Second())
end

-- Format pending count text, appending "(FULL)" when at capacity.
local function formatPendingText(count)
  local text = count .. " pending score" .. (count == 1 and "" or "s")
  if count >= MAX_PENDING_SCORES then
    text = text .. " (FULL)"
  end
  return text
end

-- Return appropriate color for the pending label based on count.
local function pendingLabelColor(count)
  if count >= MAX_PENDING_SCORES then
    return { 1, 0.3, 0.3, 1 } -- Red when full
  end
  return { 1, 0.8, 0.2, 1 }   -- Yellow/orange
end

-- -------------------------------------------------------------------------------------------------

-- -------------------------------------------------------------------------------------------------
-- Eligibility checks (refactored from ValidForGrooveStats in SL-Helpers-GrooveStats.lua)
-- We only submit scores when a collection of sanity conditions are satisfied.  These are
-- intended to prevent accidental submission of obviously invalid scores – not to be
-- tamper‑proof.  This version is self‑contained for ArrowCloud usage and returns a rich result
-- for future UI/telemetry use.
--
-- ArrowCloud.isEligible(player, opts?) -> {
--    ok = boolean,
--    checks = { { id=string, pass=boolean, desc=string } ... },
--    failures = { <id>, ... }
-- }
-- opts.ignoreCourse (boolean)  : if true, we will not invalidate due to course mode.
-- opts.logger (function(msg))  : optional logger (defaults to debugPrint)
-- -------------------------------------------------------------------------------------------------

function ArrowCloud.isEligible(player, opts)
  opts = opts or {}
  local log = opts.logger or debugPrint
  local pn = ToEnumShortString(player)

  local results = { ok = true, checks = {}, failures = {} }

  local function addCheck(id, desc, pass)
    table.insert(results.checks, { id = id, desc = desc, pass = pass })
    if not pass then
      results.ok = false
      table.insert(results.failures, id)
    end
  end

  -- 1. Game must be dance
  addCheck("game", "Game type must be 'dance'", GAMESTATE:GetCurrentGame():GetName() == "dance")

  -- 2. Style not solo (GrooveStats / ArrowCloud currently single/versus/double only)
  local styleName = GAMESTATE:GetCurrentStyle():GetName()
  addCheck("style", "Style must not be 'solo'", styleName ~= "solo")

  -- 3. Not course mode (can be optionally ignored by caller – e.g. for Nonstop handler)
  if not opts.ignoreCourse then
    addCheck("course", "Not a course/nonstop/endless chart", not GAMESTATE:IsCourseMode())
  else
    addCheck("course", "Course mode ignored (override)", true)
  end

  -- 4. GameMode must be ITG (ArrowCloud currently tailored to ITG / FA+ scoring expectations)
  addCheck("gamemode", "GameMode must be ITG", SL.Global.GameMode == "ITG")

  -- 5. LifeDifficultyScale <= 1 (standard or harder)
  addCheck("lifediff", "LifeDifficultyScale must be standard or harder (<=1)",
    PREFSMAN:GetPreference("LifeDifficultyScale") <= 1)

  -- TimingWindowScale and granular timing window metric validation intentionally omitted:
  -- backend recomputes and validates precise timing data.

  -- 8. Rate between 0.10x and 10.00x (inclusive)
  -- This is super extreme ends of what will ever actually be done. The backend actually gates
  -- this on a per leaderboard basis and today all leaderboards require exactly 1.0 rate, so
  -- this is simply a future looking idea.
  local rate = SL.Global.ActiveModifiers.MusicRate * 100
  addCheck("rate", "Music Rate must be 0.10x - 10.00x", rate >= 10 and rate <= 1000)

  -- Player options for note removal/addition
  local po = GAMESTATE:GetPlayerState(player):GetPlayerOptions("ModsLevel_Preferred")
  local removes = (po:Little() or po:NoHolds() or po:NoStretch() or po:NoHands() or po:NoJumps() or po:NoFakes() or po:NoLifts() or po:NoQuads() or po:NoRolls())
  addCheck("no_remove", "No note-removal mods active", not removes)

  local adds = (po:Wide() or po:Skippy() or po:Quick() or po:Echo() or po:BMRize() or po:Stomp() or po:Big())
  addCheck("no_add", "No note-addition mods active", not adds)

  -- Fail type must be Immediate or ImmediateContinue
  local failType = GAMESTATE:GetPlayerFailType(player)
  local ftValid = (failType == "FailType_Immediate" or failType == "FailType_ImmediateContinue")
  addCheck("failtype", "Fail type must be Immediate/ImmediateContinue", ftValid)

  -- Must be a human player unless override provided via opts.allowAutoplay
  local allowAutoplay = opts.allowAutoplay == true
  addCheck("human", allowAutoplay and "Autoplay allowed (testing override)" or "Player must be human (no autoplay)",
    IsHumanPlayer(player) or allowAutoplay)

  -- MinTNSToScoreNotes cannot hide W1/W2 (must be Greats or worse)
  local minTNSToScoreNores = ToEnumShortString(PREFSMAN:GetPreference("MinTNSToScoreNotes"))
  local rehitsOk = (SL.Global.GameMode == "ITG") and (minTNSToScoreNores ~= "W1" and minTNSToScoreNores ~= "W2") or false
  addCheck("rehit", "MinTNSToScoreNotes must be >= W3", rehitsOk)

  -- Log summary (only if failing) – compact
  if not results.ok then
    local msgs = {}
    for _, c in ipairs(results.checks) do if not c.pass then table.insert(msgs, c.id) end end
    log("Eligibility failed for P" .. (pn == "P1" and "1" or "2") .. ": " .. table.concat(msgs, ","))
  end

  return results
end

-- Finds the theme's "ScreenEval Common" ActorFrame on the current screen, for the optional
-- input-priority hooks it may expose (DirectInputToACResultDialog / DirectInputFromACResultDialog).
-- Returns nil unless every step of the walk yields an actor carrying the method we need next.
-- The step that matters: when an ActorFrame has more than one child with the requested name,
-- GetChild returns a plain Lua table of them rather than an actor. That's what happens on
-- ScreenProfileSave -- OffCommand reaches the "restore" path after the eval screen is already
-- gone and the top screen has changed -- and a table has no GetChild method, so a plain
-- `overlay and overlay:GetChild(...)` guard passes (a table is truthy) and then throws,
-- aborting the rest of whatever command we're in. (Seen 13 times in one session's log:
-- 'attempt to call method GetChild (a nil value)'.)
--
-- Note this cannot be a type() check: actors ARE tables here (ITGmania registers Actor with
-- LUA_REGISTER_INSTANCED_BASE_CLASS, which pushes a LuaClass table rather than a userdata), so
-- a userdata test rejects everything and silently disables these hooks entirely.
local function hasMethod(obj, name)
  return type(obj) == "table" and type(obj[name]) == "function"
end

local function findEvalCommon(top, command)
  if not hasMethod(top, "GetChild") then return nil end
  local overlay = top:GetChild("Overlay")
  if not hasMethod(overlay, "GetChild") then return nil end
  local evalCommon = overlay:GetChild("ScreenEval Common")
  if not hasMethod(evalCommon, "queuecommand") then return nil end
  if not hasMethod(evalCommon, "GetCommand") or not evalCommon:GetCommand(command) then return nil end
  return evalCommon
end

local function setResultDialogInput(top, open)
  local command = open and "DirectInputToModuleOverlay" or "DirectInputFromModuleOverlay"
  local evalCommon = findEvalCommon(top, command)
  if not evalCommon then
    command = open and "DirectInputToACResultDialog" or "DirectInputFromACResultDialog"
    evalCommon = findEvalCommon(top, command)
  end
  if evalCommon then
    evalCommon:playcommand(command)
  end
end

-- Utility functions
debugPrint = function(message)
  if Trace then Trace(MODULE_TAG .. " " .. message) end
end

local function printTable(t, indent)
  indent = indent or 0
  local indentStr = string.rep("  ", indent)

  for k, v in pairs(t) do
    if type(v) == "table" then
      debugPrint(indentStr .. tostring(k) .. ":")
      printTable(v, indent + 1)
    else
      debugPrint(indentStr .. tostring(k) .. ": " .. tostring(v))
    end
  end
end

local function getPlayerIndex(player)
  return (player == PLAYER_1) and 0 or 1
end

local function getPlayerProfilePath(player)
  local profilePath = PROFILEMAN:GetProfileDir(getPlayerIndex(player))
  if not profilePath or profilePath == "" then
    return nil
  end
  return profilePath
end

local function getArrowCloudIniPath(player)
  local profilePath = getPlayerProfilePath(player)
  if not profilePath then
    return nil
  end
  return profilePath .. "ArrowCloud.ini"
end

local function ensureArrowCloudIniExists(player)
  local filePath = getArrowCloudIniPath(player)
  if not filePath then
    return nil
  end

  if not FILEMAN:DoesFileExist(filePath) then
    IniFile.WriteFile(filePath, {
      ["ArrowCloud"] = {
        ["ApiKey"] = "",
        ["AllowAutoplay"] = "0"
      }
    })
  end
  return filePath
end

local function writeApiKey(player, apiKey)
  local filePath = ensureArrowCloudIniExists(player)
  if not filePath then
    return false, "Profile path unavailable"
  end

  local contents = IniFile.ReadFile(filePath) or {}
  contents["ArrowCloud"] = contents["ArrowCloud"] or {}
  contents["ArrowCloud"]["ApiKey"] = apiKey or ""
  if contents["ArrowCloud"]["AllowAutoplay"] == nil then
    contents["ArrowCloud"]["AllowAutoplay"] = "0"
  end

  IniFile.WriteFile(filePath, contents)
  return true
end

-- Profile and API key management (returns table { apiKey, allowAutoplay })
local function readApiKey(player)
  local playerIndex = (player == PLAYER_1) and 0 or 1
  local profilePath = PROFILEMAN:GetProfileDir(playerIndex)
  local filePath = profilePath and (profilePath .. "ArrowCloud.ini") or nil
  local apiKey
  local allowAutoplay = false

  if not profilePath or profilePath == "" then
    return { apiKey = nil, allowAutoplay = false }
  end

  if not FILEMAN:DoesFileExist(filePath) then
    IniFile.WriteFile(filePath, {
      ["ArrowCloud"] = {
        ["ApiKey"] = "",
        ["AllowAutoplay"] = "0" -- set to 1 for testing autoplay submissions
      }
    })
  else
    local contents = IniFile.ReadFile(filePath)
    if contents["ArrowCloud"] then
      if contents["ArrowCloud"]["ApiKey"] then
        apiKey = contents["ArrowCloud"]["ApiKey"]
      end
      if contents["ArrowCloud"]["AllowAutoplay"] ~= nil then
        allowAutoplay = tostring(contents["ArrowCloud"]["AllowAutoplay"]) == "1"
      else
        contents["ArrowCloud"]["AllowAutoplay"] = "0"
        IniFile.WriteFile(filePath, contents)
      end
    end
  end

  return { apiKey = apiKey, allowAutoplay = allowAutoplay }
end

-- Simple JSON parsing utility using JsonDecode
local function parseArrowCloudResponse(jsonString)
  if not jsonString or type(jsonString) ~= "string" then
    return nil
  end

  -- Use JsonDecode to parse the entire response
  local success, decoded = pcall(JsonDecode, jsonString)
  if not success then
    debugPrint("ArrowCloud: Failed to parse JSON response")
    return nil
  end

  if not decoded or type(decoded) ~= "table" then
    return nil
  end

  return decoded
end

-- JSON encoding utilities
local function escapeJsonString(str)
  local replacements = {
    ['"'] = '\\"',
    ['\\'] = '\\\\',
    ['\b'] = '\\b',
    ['\f'] = '\\f',
    ['\n'] = '\\n',
    ['\r'] = '\\r',
    ['\t'] = '\\t'
  }
  return str:gsub('[%z\1-\31\\"]', replacements)
end

local function encodeJsonValue(value)
  local valueType = type(value)

  if valueType == "string" then
    return '"' .. escapeJsonString(value) .. '"'
  elseif valueType == "number" or valueType == "boolean" then
    return tostring(value)
  elseif valueType == "table" then
    local isArray = true
    local maxIndex = 0

    for k, _ in pairs(value) do
      if type(k) ~= "number" or k <= 0 or math.floor(k) ~= k then
        isArray = false
        break
      end
      if k > maxIndex then
        maxIndex = k
      end
    end

    local result = {}
    if isArray then
      for i = 1, maxIndex do
        table.insert(result, encodeJsonValue(value[i]))
      end
      return "[" .. table.concat(result, ",") .. "]"
    else
      for k, v in pairs(value) do
        table.insert(result, '"' .. escapeJsonString(k) .. '":' .. encodeJsonValue(v))
      end
      return "{" .. table.concat(result, ",") .. "}"
    end
  else
    return "null"
  end
end

local function encodeJson(value)
  return encodeJsonValue(value)
end

local function redactSecrets(text)
  if text == nil then
    return ""
  end
  if type(text) ~= "string" then
    text = tostring(text)
  end

  local redacted = text
  redacted = redacted:gsub('("apiKey"%s*:%s*")([^"]*)(")', '%1[REDACTED]%3')
  redacted = redacted:gsub('("pollToken"%s*:%s*")([^"]*)(")', '%1[REDACTED]%3')
  redacted = redacted:gsub('("Authorization"%s*:%s*"Bearer%s+)([^"]+)(")', '%1[REDACTED]%3')
  return redacted
end

local function summarizeBody(body, maxLen)
  local safe = redactSecrets(body)
  maxLen = maxLen or 280
  if #safe > maxLen then
    safe = safe:sub(1, maxLen) .. "..."
  end
  return safe
end

local function logHttpResponse(tag, response)
  if type(response) ~= "table" then
    debugPrint(tag .. " response=(non-table) " .. summarizeBody(response))
    return
  end

  local status = response.statusCode
  local err = response.error and ToEnumShortString(response.error) or "nil"
  local bodySummary = summarizeBody(response.body)
  debugPrint(tag .. " status=" .. tostring(status) .. " error=" .. tostring(err) .. " body=" .. bodySummary)
end

local function decodeJsonSafe(body)
  if not body or type(body) ~= "string" or body == "" then
    return nil
  end
  local ok, parsed = pcall(JsonDecode, body)
  if ok and type(parsed) == "table" then
    return parsed
  end
  return nil
end

local function isHttpOk(response)
  if type(response) ~= "table" then
    return false
  end
  local status = response.statusCode
  return status ~= nil and status >= 200 and status < 300
end

local function requestAuthCheck(apiKey, onDone)
  NETWORK:HttpRequest {
    url = BASE_URL .. AUTH_CHECK_PATH,
    method = "GET",
    headers = {
      ["Content-Type"] = "application/json",
      ["Authorization"] = "Bearer " .. apiKey
    },
    connectTimeout = 8,
    transferTimeout = 8,
    onResponse = function(response)
      logHttpResponse("AuthCheck", response)
      if onDone then
        onDone(response, isHttpOk(response), decodeJsonSafe(response and response.body))
      end
    end
  }
end

local function requestDeviceLoginStart(payload, onDone)
  NETWORK:HttpRequest {
    url = BASE_URL .. DEVICE_LOGIN_START_PATH,
    method = "POST",
    body = encodeJson(payload or {}),
    headers = {
      ["Content-Type"] = "application/json"
    },
    connectTimeout = 8,
    transferTimeout = 12,
    onResponse = function(response)
      logHttpResponse("DeviceLoginStart", response)
      if onDone then
        onDone(response, isHttpOk(response), decodeJsonSafe(response and response.body))
      end
    end
  }
end

local function getMachineLabel()
  local configured = PREFSMAN and PREFSMAN:GetPreference("MachineName") or ""
  if configured and type(configured) == "string" and configured:gsub("%s+", "") ~= "" then
    return configured
  end
  return "ITGMania Machine"
end

local function isEligibleQrLoginPlayer(player)
  return player ~= nil
    and GAMESTATE:IsHumanPlayer(player)
    and GAMESTATE:IsSideJoined(player)
    and PROFILEMAN:IsPersistentProfile(player)
end

local function hasAnyEligibleQrLoginPlayer()
  for player in ivalues(GAMESTATE:GetHumanPlayers()) do
    if isEligibleQrLoginPlayer(player) then
      return true
    end
  end
  return false
end

local qrencode_device_login = nil
local function getQrEncoder()
  if qrencode_device_login ~= nil then
    return qrencode_device_login
  end

  local path = THEME:GetPathB("", "_modules/QR Code/qrencode.lua")
  local chunk, err = loadfile(path)
  if not chunk then
    debugPrint("QR loadfile failed: " .. tostring(err))
    return nil
  end

  local ok, module = pcall(chunk)
  if not ok then
    debugPrint("QR module execution failed: " .. tostring(module))
    return nil
  end

  qrencode_device_login = module
  return qrencode_device_login
end

local function buildQrVertices(url, size)
  if not url or url == "" then
    return nil, nil
  end

  local encoder = getQrEncoder()
  if not encoder or not encoder.qrcode then
    return nil, nil
  end

  local callOk, qrOk, modules = pcall(encoder.qrcode, url)
  if not callOk or not qrOk or type(modules) ~= "table" then
    debugPrint("QR encode failed for device-login URL (callOk=" .. tostring(callOk) .. ", qrOk=" .. tostring(qrOk) .. ", modulesType=" .. tostring(type(modules)) .. ")")
    return nil, nil
  end

  local verts = {}
  for c, column in ipairs(modules) do
    for m, module in ipairs(column) do
      local clr = (module > 0) and Color.Black or Color.White
      table.insert(verts, { { m - 1, c - 1, 0 }, clr })
      table.insert(verts, { { m, c - 1, 0 }, clr })
      table.insert(verts, { { m, c, 0 }, clr })
      table.insert(verts, { { m - 1, c, 0 }, clr })
    end
  end

  local pixelSize = size / #modules
  return verts, pixelSize
end

local function requestDeviceLoginPoll(sessionId, pollToken, onDone)
  NETWORK:HttpRequest {
    url = BASE_URL .. DEVICE_LOGIN_POLL_PATH,
    method = "POST",
    body = encodeJson({ sessionId = sessionId, pollToken = pollToken }),
    headers = {
      ["Content-Type"] = "application/json"
    },
    connectTimeout = 8,
    transferTimeout = 10,
    onResponse = function(response)
      -- Keep poll logging concise and redacted to avoid leaking token/key material.
      if not isHttpOk(response) then
        logHttpResponse("DeviceLoginPoll", response)
      end
      if onDone then
        onDone(response, isHttpOk(response), decodeJsonSafe(response and response.body))
      end
    end
  }
end

-- Save a failed score submission for later retry.
-- Appends a single JSONL line: {"hash":"...","data":{...}}
-- Returns true on success, false on failure, "full" if at cap.
savePendingScore = function(player, data, hash)
  local path = getPendingScoresPath(player)
  if not path then
    debugPrint("No profile path for pending score")
    return false
  end

  local lines = readPendingLines(player)

  if #lines >= MAX_PENDING_SCORES then
    debugPrint("Pending scores at capacity (" .. MAX_PENDING_SCORES .. "), cannot save")
    return "full"
  end

  -- Wrap the payload with its hash and timestamp so we know which endpoint to retry
  local wrapper = { hash = hash, data = data, pendingDate = getCurrentTimestamp() }
  local jsonLine = encodeJson(wrapper)

  table.insert(lines, jsonLine)
  if writePendingLines(player, lines) then
    debugPrint("Saved pending score (" .. #lines .. "/" .. MAX_PENDING_SCORES .. ")")
    return true
  else
    debugPrint("Failed to write pending scores file")
    return false
  end
end

-- HTTP communication
local submissionRetries = {}
local function sendScoreData(data, apiKey, hash, player, isSilent, onComplete, retry)
  if not retry then
    retry = { screen=SCREENMAN:GetTopScreen(), attempts=0 }
    submissionRetries[player] = retry
    retry.Send = function() sendScoreData(data, apiKey, hash, player, isSilent, onComplete, retry) end
  end
  retry.canRetry = false
  local url = BASE_URL .. "/v1/chart/" .. hash .. "/play"

  local jsonBody = encodeJson(data)

  retry.request = NETWORK:HttpRequest {
    url = url,
    method = "POST",
    body = jsonBody,
    connectTimeout = 10,
    transferTimeout = 15,
    headers = {
      ["Content-Type"] = "application/json",
      ["Authorization"] = "Bearer " .. apiKey
    },
    onResponse = function(response)
      if submissionRetries[player] ~= retry or SCREENMAN:GetTopScreen() ~= retry.screen then
        return
      end
      retry.request = nil
      local ok = false
      local status = nil
      local err = nil
      local body = ""
      local responseData = nil
      if type(response) == "table" then
        status = response.statusCode
        err = response.error and ToEnumShortString(response.error) or nil
        body = response.body or ""
        if type(body) ~= "string" then body = tostring(body) end

        ok = (status ~= nil and status >= 200 and status < 300)

        -- Try to parse JSON response for dialog content
        if ok and body and #body > 0 then
          responseData = parseArrowCloudResponse(body)
        end

        local timedOut = err == "Timeout" or status == 408 or status == 504
        if not ok and timedOut and retry.attempts < 4 then
          retry.deadline = GetTimeSinceStart() + 2^(retry.attempts+1)
          retry.countdown = nil
          return
        end
        retry.canRetry = not ok and (timedOut or status == 0 or (status and status >= 500)) and err ~= "Blocked"
        if not ok then
          local decodedOk, decoded = pcall(JsonDecode, body)
          retry.message = decodedOk and type(decoded) == "table" and decoded.error or nil
        end

        -- Leave timeout retries in memory; persist offline scores only after they finish.
        if ENABLE_PENDING_SCORES and not ok and status == 0 then
          local saveResult = savePendingScore(player, data, hash)
          -- A queued score is retried by the pending-score handler, not F5.
          if saveResult == true then retry.canRetry = false end
          if saveResult == "full" then
            MESSAGEMAN:Broadcast("ArrowCloudPendingFull", { player = player and ToEnumShortString(player) or nil })
          end
        end

        -- Truncate body for logging after we've tried to parse it
        if #body > 256 then body = body:sub(1, 256) .. "…" end
      else
        -- Legacy path; treat as failure but log what we saw.
        body = tostring(response)
      end

      -- Log errors only
      if not ok then
        -- Include the chart hash and URL: a 404 here means the server doesn't recognise the
        -- chart, and without the hash there's no way to tell whether that's an unregistered
        -- chart or a hash we computed wrongly.
        debugPrint("ArrowCloud submit failed: status=" .. tostring(status) ..
          (err and (" error=" .. err) or "") ..
          " hash=" .. tostring(hash) ..
          (body and body ~= "" and (" body=" .. tostring(body)) or ""))
      end

      -- Notify UI listeners on evaluation screens (unless silent)
      if not isSilent then
        local pn = player and ToEnumShortString(player) or nil
        MESSAGEMAN:Broadcast("ArrowCloudSubmitResult", {
          ok = ok,
          player = pn,
          status = status,
          error = err,
          message = retry.message,
          canRetry = retry.canRetry,
          responseData = responseData
        })
      end

      -- Call completion callback if provided
      if onComplete then
        onComplete(ok, status)
      end
    end
  }
end

local function createRetryActor()
  return Def.Actor{
    ModuleCommand=function(self)
      self:stoptweening()
      self.screen = SCREENMAN:GetTopScreen()
      if not self.input then
        self.input = function(event)
          if SCREENMAN:GetTopScreen() ~= self.screen or event.type ~= "InputEventType_FirstPress" or
              not event.DeviceInput or event.DeviceInput.button ~= "DeviceButton_f5" then return false end
          local parent = self:GetParent()
          if parent.resultDialogVisible and (parent.resultDialogVisible.P1 or parent.resultDialogVisible.P2) then return false end
          local retried = false
          for player, retry in pairs(submissionRetries) do
            if retry.screen == self.screen and retry.canRetry then
              retry.attempts, retry.deadline = 0, nil
              MESSAGEMAN:Broadcast("ArrowCloudSubmitResult", {player=ToEnumShortString(player), submitting=true})
              retry.Send()
              retried = true
            end
          end
          return retried
        end
        self.screen:AddInputCallback(self.input)
      end
      self:queuecommand("RetryTick")
    end,
    RetryTickCommand=function(self)
      if SCREENMAN:GetTopScreen() ~= self.screen then return end
      local now = GetTimeSinceStart()
      for player, retry in pairs(submissionRetries) do
        if retry.screen == self.screen and retry.deadline then
          local remaining = math.max(0, math.ceil(retry.deadline-now))
          if remaining == 0 then
            retry.deadline = nil
            retry.attempts = retry.attempts+1
            MESSAGEMAN:Broadcast("ArrowCloudSubmitResult", {player=ToEnumShortString(player), submitting=true})
            retry.Send()
          elseif retry.countdown ~= remaining then
            retry.countdown = remaining
            MESSAGEMAN:Broadcast("ArrowCloudSubmitResult", {player=ToEnumShortString(player), retrySeconds=remaining})
          end
        end
      end
      self:sleep(0.25):queuecommand("RetryTick")
    end,
    OffCommand=function(self)
      self:stoptweening()
      if self.input and self.screen then
        -- ScreenChanged can arrive after the previous screen has been destroyed.
        pcall(function() self.screen:RemoveInputCallback(self.input) end)
      end
      self.input = nil
      for player, retry in pairs(submissionRetries) do
        if retry.screen == self.screen then
          submissionRetries[player] = nil
          if retry.request then retry.request:Cancel() end
        end
      end
      self.screen = nil
    end
  }
end

local function updateRetryStatus(self, params)
  local label = self:GetChild(params.player == "P1" and "ACSubmitP1" or "ACSubmitP2")
  local errorLabel = self:GetChild(params.player == "P1" and "ACErrorP1" or "ACErrorP2")
  if params.submitting or params.retrySeconds then
    self.waiting[params.player] = true
    self.pendingResultResponses[params.player] = true
    if label then label:settext(params.submitting and "Arrow Cloud: submitting…" or "Arrow Cloud: timed out") end
    if errorLabel then errorLabel:settext(params.retrySeconds and ("Retrying in "..params.retrySeconds.."s") or "") end
    return true
  end
  return false
end

-- Pull a file extension off a URL's path (ignoring any query string), defaulting to "png"
-- since that's what result images are typically served as.
local function getUrlExtension(url)
  if type(url) ~= "string" then return "png" end
  local pathPart = url:match("^[^%?]+") or url
  local ext = pathPart:match("%.([%a%d]+)$")
  if ext and #ext > 0 and #ext <= 5 then
    return ext:lower()
  end
  return "png"
end

-- Downloads each URL in `urls` (from a submission response's "resultImages") into the engine's
-- /Downloads/ sandbox and copies it to Save/ArrowCloud/Results/ before the callback
-- returns. Uses a fixed per-player/per-index filename
-- ("ArrowCloud_<P1|P2>_Result<n>.<ext>") so storage stays bounded rather than accumulating a new
-- file per submission -- NETWORK:HttpRequest's downloadFile option truncates and overwrites an
-- existing file at that path, so this is safe. (Getting the *displayed* Sprite to actually pick up
-- the new bytes on a reused path is a separate problem -- the engine's texture manager caches by
-- texture ID and won't notice the file changed -- handled at display time in
-- createACResultImageDialogActor's applyContent by giving each batch its own texture-hint token.)
-- Calls onComplete(paths) once every URL has been attempted, where `paths` only contains the
-- local /Downloads/ paths that downloaded successfully.
local function downloadResultImages(urls, player, onComplete)
  local pn = player and ToEnumShortString(player) or "P1"
  local successfulPaths = {}
  local imageError
  local screen = SCREENMAN:GetTopScreen()

  local function attempt(index)
    if SCREENMAN:GetTopScreen() ~= screen then return end
    local url = urls[index]
    if index > math.min(#urls, 4) then
      onComplete(successfulPaths, imageError)
      return
    end
    if type(url) ~= "string" or #url > 2048 or not url:match("^https?://") then
      attempt(index + 1)
      return
    end

    local filename = "ArrowCloud_" .. pn .. "_Result" .. index .. "." .. getUrlExtension(url)
    local localPath = "/Save/ArrowCloud/Results/" .. filename

    local request
    request = NETWORK:HttpRequest {
      url = url,
      downloadFile = filename,
      connectTimeout = 6,
      transferTimeout = 15,
      onProgress = function(current, total)
        if request and (SCREENMAN:GetTopScreen() ~= screen or current > 8*1024*1024 or total > 8*1024*1024) then
          request:Cancel()
        end
      end,
      onResponse = function(response)
        if SCREENMAN:GetTopScreen() ~= screen then return end
        -- Streamed downloads leave cached directory sizes stale and downloadSize at zero.
        -- Read at most one byte beyond the limit; Tell counts binary bytes, including NULs.
        local size = 0
        if type(response) == "table" and response.statusCode == 200 then
          local file = RageFileUtil.CreateRageFile()
          if file:Open("/Downloads/" .. filename, 1) then
            file:ReadBytes(8*1024*1024+1)
            size = file:Tell()
            file:Close()
          end
          file:destroy()
        end
        if type(response) == "table" and response.statusCode == 200 and
            size > 0 and size <= 8*1024*1024 and
            FILEMAN:Copy("/Downloads/" .. filename, localPath) then
          table.insert(successfulPaths, localPath)
        else
          local blocked = type(response) == "table" and response.error and ToEnumShortString(response.error) == "Blocked"
          local host = url:match("^https?://([^/]+)")
          imageError = blocked and ("Allow " .. host .. " in Network Permissions") or "Could not load ArrowCloud result image."
          debugPrint("ArrowCloud: failed to download result image " .. tostring(index) ..
            " (status=" .. tostring(type(response) == "table" and response.statusCode or "?") .. "): " .. imageError)
        end
        attempt(index + 1)
      end
    }
  end

  attempt(1)
end

-- Event results share the result-image carousel and the evaluation leaderboard pane.
local function eventPages(response)
  local pages = {}
  if type(response) ~= "table" or type(response.eventLeaderboards) ~= "table" then return pages end
  for _, event in ipairs(response.eventLeaderboards) do
    if type(event) == "table" then
      local messages = {}
      for _, message in ipairs(type(event.messages) == "table" and event.messages or {}) do
        if type(message) == "string" and #messages < 8 then messages[#messages+1] = message end
      end
      local boards = type(event.leaderboards) == "table" and event.leaderboards or {}
      if #boards == 0 and #messages > 0 then boards = {{}} end
      for _, board in ipairs(boards) do
        if type(board) == "table" and #pages < 8 then
          pages[#pages+1] = {
            Name=event.eventName or "Arrow Cloud", Type=board.type or "",
            Messages=messages, Entries=type(board.entries) == "table" and board.entries or {}
          }
        end
      end
    end
  end
  return pages
end

local function resultPages(response, player, onComplete)
  local images = type(response.resultImages) == "table" and response.resultImages or {}
  if not SL.ArrowCloud.Module.ShowResultDialogs then
    onComplete({})
    return
  end
  downloadResultImages(images, player, function(paths, imageError)
    -- Use ArrowCloud's artwork and page order. Structured results are a fallback.
    local pages = #paths > 0 and paths or eventPages(response)
    onComplete(pages, imageError)
  end)
end

-- Retry pending scores from previous sessions.
-- Processes scores one at a time from the front of the JSONL file.
-- Because each successful removal shifts line indices, we always retry
-- the first entry and re-read after each success.
local function retryPendingScores(player, callback)
  if not ENABLE_PENDING_SCORES then
    if callback then callback(0, true) end
    return
  end

  local pendingScores = loadPendingScores(player)

  if #pendingScores == 0 then
    if callback then callback(0, true) end
    return
  end

  debugPrint("Retrying " .. #pendingScores .. " pending score(s)")

  local successCount = 0
  local remaining = #pendingScores

  for _, pending in ipairs(pendingScores) do
    local config = readApiKey(player)
    if config and config.apiKey and config.apiKey ~= "" then
      local url = BASE_URL .. "/v1/chart/" .. pending.hash .. "/play"
      -- Mark as a pending retry with the original play timestamp
      pending.innerData.wasPending = true
      pending.innerData.pendingDate = pending.pendingDate or getCurrentTimestamp()
      -- Re-encode inner data for the HTTP body
      local body = encodeJson(pending.innerData)

      NETWORK:HttpRequest {
        url = url,
        method = "POST",
        body = body,
        headers = {
          ["Content-Type"] = "application/json",
          ["Authorization"] = "Bearer " .. config.apiKey
        },
        onResponse = function(response)
          local ok = false
          local status = nil

          if type(response) == "table" then
            status = response.statusCode
            ok = (status ~= nil and status >= 200 and status < 300)
          end

          if ok then
            -- Remove by re-reading lines and finding the matching one
            -- (indices may have shifted from earlier removals in the same batch)
            local currentLines = readPendingLines(player)
            for idx, line in ipairs(currentLines) do
              if line == pending.data then
                removePendingScore(player, idx)
                break
              end
            end
            successCount = successCount + 1
            debugPrint("Successfully retried pending score #" .. pending.lineIndex)
          else
            debugPrint("Retry failed for pending score #" .. pending.lineIndex .. " (status: " .. tostring(status) .. ")")
          end

          remaining = remaining - 1
          local isComplete = (remaining == 0)
          if callback then
            callback(successCount, isComplete)
          end
        end
      }
    else
      remaining = remaining - 1
      local isComplete = (remaining == 0)
      if callback then
        callback(successCount, isComplete)
      end
    end
  end
end

-- Game data collection functions
local function getLifebarData(player)
  local steps = GAMESTATE:GetCurrentSteps(player)
  local timingData = steps:GetTimingData()
  local firstSecond = math.min(timingData:GetElapsedTimeFromBeat(0), 0)
  local chartStartSecond = GAMESTATE:GetCurrentSong():GetFirstSecond()
  local lastSecond = GAMESTATE:GetCurrentSong():GetLastSecond()
  local duration = lastSecond - firstSecond

  local lifebarData = {}
  local playerStageStats = STATSMAN:GetCurStageStats():GetPlayerStageStats(player)
  local lifeRecord = playerStageStats:GetLifeRecord(lastSecond, 100)

  for i, lifebarValue in ipairs(lifeRecord) do
    local stepSecond = chartStartSecond + (i - 1) * (duration / #lifeRecord)
    local xValue = stepSecond
    local yValue = lifebarValue
    table.insert(lifebarData, { x = xValue, y = yValue })
  end

  return lifebarData
end

local function getNPSData(player)
  if GAMESTATE:IsCourseMode() then return {} end

  local pn = ToEnumShortString(player)
  local steps = GAMESTATE:GetCurrentSteps(player)
  local song = GAMESTATE:GetCurrentSong()
  if not steps or not song then return {} end

  -- Current SL keeps chart analysis in Steps rather than SL.Streams.
  local streams = SL[pn] and SL[pn].Streams or {}
  local peak = type(steps.GetPeakNps) == "function" and steps:GetPeakNps(player) or streams.PeakNPS
  local perMeasure = type(steps.GetNpsPerMeasure) == "function" and steps:GetNpsPerMeasure(player) or streams.NPSperMeasure
  if not (peak and perMeasure and #perMeasure > 0) then return {} end

  local timingData = steps:GetTimingData()
  local firstSecond = math.min(timingData:GetElapsedTimeFromBeat(0), 0)
  local lastSecond = song:GetLastSecond()

  local points = {}
  local started = false
  for i, nps in ipairs(perMeasure) do
    if nps > 0 then started = true end
    if started then
      local t = timingData:GetElapsedTimeFromBeat((i - 1) * 4)
      local normX = 0
      if lastSecond > firstSecond then
        normX = (t - firstSecond) / (lastSecond - firstSecond)
      end
      if normX < 0 then normX = 0 elseif normX > 1 then normX = 1 end
      local normY = 0
      if peak > 0 then normY = nps / peak end
      if normY < 0 then normY = 0 elseif normY > 1 then normY = 1 end
      table.insert(points, { x = normX, y = normY, nps = nps, measure = i - 1 })
    end
  end

  return {
    points = points,
    peakNPS = peak,
    firstSecond = firstSecond,
    lastSecond = lastSecond
  }
end

local function getTimingData(player)
  local pn = ToEnumShortString(player)
  local sequential_offsets = SL[pn].Stages.Stats[SL.Global.Stages.PlayedThisGame + 1].sequential_offsets
  local worst_window = GetTimingWindow(math.max(2, GetWorstJudgment(sequential_offsets)))
  return sequential_offsets, worst_window
end

local function getRadarData(player)
  local playerStageStats = STATSMAN:GetCurStageStats():GetPlayerStageStats(player)
  local radarCategories = { 'Holds', 'Mines', 'Rolls' }
  local radarValues = {}

  for _, category in ipairs(radarCategories) do
    radarValues[category] = {}
    radarValues[category][1] = playerStageStats:GetRadarActual():GetValue("RadarCategory_" .. category)
    radarValues[category][2] = playerStageStats:GetRadarPossible():GetValue("RadarCategory_" .. category)
    radarValues[category][2] = clamp(radarValues[category][2], 0, 999)
  end

  return radarValues
end

-- Player modifiers analysis
local function getPlayerModifiers(player)
  local pn = ToEnumShortString(player)
  local playerOptions = GAMESTATE:GetPlayerState(pn):GetPlayerOptions("ModsLevel_Preferred")

  -- Speed modifier detection
  local function getSpeedModifier()
    local cmod, cmodeSpeed = playerOptions:CMod()
    local mmod, mmodSpeed = playerOptions:MMod()
    local xmod, xmodSpeed = playerOptions:XMod()

    if cmod then
      return "C", cmod
    elseif mmod then
      return "M", mmod
    elseif xmod then
      return "X", tonumber(("%.2f"):format(xmod))
    else
      return "X", 1.0
    end
  end

  -- Mini percentage calculation
  local function getMiniPercentage()
    local mini = playerOptions:Mini()
    if mini and mini > 0 then
      return math.floor(100 * mini + 0.5)
    end
    return 100
  end

  -- Perspective detection
  local function getPerspective()
    if playerOptions:Overhead() then
      return "Overhead"
    elseif playerOptions:Hallway() then
      return "Hallway"
    elseif playerOptions:Distant() then
      return "Distant"
    elseif playerOptions:Incoming() then
      return "Incoming"
    elseif playerOptions:Space() then
      return "Space"
    else
      return "Overhead"
    end
  end

  -- Noteskin detection
  local function getNoteskin()
    local noteskin = playerOptions:NoteSkin()
    return noteskin or "default"
  end

  -- Turn modifier detection
  local function getTurnModifier()
    if playerOptions:Mirror() then
      return "Mirror"
    elseif playerOptions:Left() then
      return "Left"
    elseif playerOptions:Right() then
      return "Right"
    elseif playerOptions:LRMirror() then
      return "LR-Mirror"
    elseif playerOptions:UDMirror() then
      return "UD-Mirror"
    elseif playerOptions:Shuffle() then
      return "Shuffle"
    elseif playerOptions:SoftShuffle() then
      return "Shuffle"
    elseif playerOptions:SuperShuffle() then
      return "Shuffle"
    elseif playerOptions:HyperShuffle() then
      return "Shuffle"
    else
      return "None"
    end
  end

  -- Scroll modifier detection
  local function getScrollModifier()
    if playerOptions:Reverse() and playerOptions:Reverse() > 0.5 then
      return "Reverse"
    elseif playerOptions:Split() and playerOptions:Split() > 0.5 then
      return "Split"
    elseif playerOptions:Alternate() and playerOptions:Alternate() > 0.5 then
      return "Alternate"
    elseif playerOptions:Cross() and playerOptions:Cross() > 0.5 then
      return "Cross"
    elseif playerOptions:Centered() and playerOptions:Centered() > 0.5 then
      return "Centered"
    else
      return nil
    end
  end

  -- Disabled timing windows detection
  local function getDisabledTimingWindows()
    local disabledWindows = playerOptions:GetDisabledTimingWindows()
    if not disabledWindows or #disabledWindows == 0 then
      return "None"
    end

    local windowNames = {}
    for _, window in ipairs(disabledWindows) do
      if window == "TimingWindow_W5" then
        table.insert(windowNames, "Way Offs")
      elseif window == "TimingWindow_W4" then
        table.insert(windowNames, "Decents")
      elseif window == "TimingWindow_W1" then
        table.insert(windowNames, "Fantastics")
      elseif window == "TimingWindow_W2" then
        table.insert(windowNames, "Excellents")
      end
    end

    if #windowNames == 0 then
      return "None"
    elseif #windowNames == 1 then
      return windowNames[1]
    else
      return table.concat(windowNames, " + ")
    end
  end

  -- Acceleration modifiers detection
  local function getAccelerationModifiers()
    local accelMods = {}

    if playerOptions:Boost() and playerOptions:Boost() > 0 then
      table.insert(accelMods, "Boost")
    end
    if playerOptions:Brake() and playerOptions:Brake() > 0 then
      table.insert(accelMods, "Brake")
    end
    if playerOptions:Wave() and playerOptions:Wave() > 0 then
      table.insert(accelMods, "Wave")
    end
    if playerOptions:Expand() and playerOptions:Expand() > 0 then
      table.insert(accelMods, "Expand")
    end
    if playerOptions:Boomerang() and playerOptions:Boomerang() > 0 then
      table.insert(accelMods, "Boomerang")
    end

    return accelMods
  end

  -- Effect modifiers detection
  local function getEffectModifiers()
    local effectMods = {}

    if playerOptions:Drunk() and playerOptions:Drunk() > 0 then
      table.insert(effectMods, "Drunk")
    end
    if playerOptions:Dizzy() and playerOptions:Dizzy() > 0 then
      table.insert(effectMods, "Dizzy")
    end
    if playerOptions:Confusion() and playerOptions:Confusion() > 0 then
      table.insert(effectMods, "Confusion")
    end
    if playerOptions:Big() then
      table.insert(effectMods, "Big")
    end
    if playerOptions:Flip() and playerOptions:Flip() > 0 then
      table.insert(effectMods, "Flip")
    end
    if playerOptions:Invert() and playerOptions:Invert() > 0 then
      table.insert(effectMods, "Invert")
    end
    if playerOptions:Tornado() and playerOptions:Tornado() > 0 then
      table.insert(effectMods, "Tornado")
    end
    if playerOptions:Tipsy() and playerOptions:Tipsy() > 0 then
      table.insert(effectMods, "Tipsy")
    end
    if playerOptions:Bumpy() and playerOptions:Bumpy() > 0 then
      table.insert(effectMods, "Bumpy")
    end
    if playerOptions:Beat() and playerOptions:Beat() > 0 then
      table.insert(effectMods, "Beat")
    end

    return effectMods
  end

  -- Appearance modifiers detection
  local function getAppearanceModifiers()
    local appearanceMods = {}

    if playerOptions:Hidden() and playerOptions:Hidden() > 0 then
      table.insert(appearanceMods, "Hidden")
    end
    if playerOptions:Sudden() and playerOptions:Sudden() > 0 then
      table.insert(appearanceMods, "Sudden")
    end
    if playerOptions:Stealth() and playerOptions:Stealth() > 0 then
      table.insert(appearanceMods, "Stealth")
    end
    if playerOptions:Blink() and playerOptions:Blink() > 0 then
      table.insert(appearanceMods, "Blink")
    end
    if playerOptions:RandomVanish() and playerOptions:RandomVanish() > 0 then
      table.insert(appearanceMods, "R.Vanish")
    end

    return appearanceMods
  end

  -- Build complete modifiers structure
  local speedType, speedValue = getSpeedModifier()

  return {
    speed = {
      type = speedType,
      value = speedValue
    },
    mini = getMiniPercentage(),
    perspective = getPerspective(),
    noteskin = getNoteskin(),
    turn = getTurnModifier(),
    scroll = getScrollModifier(),
    disabledWindows = getDisabledTimingWindows(),
    acceleration = getAccelerationModifiers(),
    effect = getEffectModifiers(),
    appearance = getAppearanceModifiers(),
    visualDelay = playerOptions:VisualDelay() and math.floor(playerOptions:VisualDelay() * 1000 + 0.5) or 0
  }
end

-- Data formatting and aggregation functions
local function buildSongResultData(player, style)
  local pn = ToEnumShortString(player)
  local song = GAMESTATE:GetCurrentSong()

  -- Song metadata
  local songInfo = {
    name        = escapeJsonString(song:GetTranslitFullTitle()),
    artist      = escapeJsonString(song:GetTranslitArtist()),
    pack        = escapeJsonString(song:GetGroupName()),
    length      = string.format("%d:%02d", math.floor(song:MusicLengthSeconds() / 60),
      math.floor(song:MusicLengthSeconds() % 60)),
    stepartist  = escapeJsonString(GAMESTATE:GetCurrentSteps(player):GetAuthorCredit()),
    difficulty  = GAMESTATE:GetCurrentSteps(player):GetMeter(),
    description = escapeJsonString(GAMESTATE:GetCurrentSteps(player):GetDescription()),
    hash        = tostring(SL[pn].Streams.Hash),
    modifiers   = getPlayerModifiers(player)
  }

  -- Performance results
  local resultInfo = {
    score = FormatPercentScore(STATSMAN:GetCurStageStats():GetPlayerStageStats(player):GetPercentDancePoints()):gsub(
      "%%", ""),
    exscore = ("%.2f"):format(CalculateExScore(player)),
    grade = STATSMAN:GetCurStageStats():GetPlayerStageStats(player):GetGrade(),
    radar = getRadarData(player),
    passed = not STATSMAN:GetCurStageStats():GetPlayerStageStats(player):GetFailed(),
  }

  -- Gameplay data
  local timingData, worst_window = getTimingData(player)
  local lifebarInfo = getLifebarData(player)

  -- Combined result
  return {
    songName = songInfo.name,
    artist = songInfo.artist,
    pack = songInfo.pack,
    length = songInfo.length,
    stepartist = songInfo.stepartist,
    difficulty = songInfo.difficulty,
    description = songInfo.description,
    itgScore = resultInfo.score,
    exScore = resultInfo.exscore,
    grade = resultInfo.grade,
    passed = resultInfo.passed,
    hash = songInfo.hash,
    timingData = timingData,
    lifebarInfo = lifebarInfo,
    worstWindow = worst_window,
    style = style,
    modifiers = songInfo.modifiers,
    radar = resultInfo.radar,
    npsInfo = getNPSData(player),
    usedAutoplay = not IsHumanPlayer(player),
    musicRate = SL.Global.ActiveModifiers and SL.Global.ActiveModifiers.MusicRate or 1,
    _arrowCloudBodyVersion = "1.2"
  }
end

--------------------------------------------------------------------------------------------------

local function buildCourseResultData(player, style)
  local pn = ToEnumShortString(player)
  local course = GAMESTATE:GetCurrentCourse()
  local trail = GAMESTATE:GetCurrentTrail(player)

  -- Course metadata
  local courseInfo = {
    name        = escapeJsonString(course:GetTranslitFullTitle()),
    pack        = escapeJsonString(course:GetGroupName()),
    difficulty  = trail:GetMeter(),
    description = escapeJsonString(course:GetDescription()),
    entries     = "[",
    hash        = BinaryToHex(CRYPTMAN:SHA1File(course:GetCourseDir())):sub(1, 16),
    scripter    = escapeJsonString(course:GetScripter()),
    modifiers   = getPlayerModifiers(player)
  }

  -- Build course entries list
  local trailSteps = trail:GetTrailEntries()
  for i in ipairs(trailSteps) do
    courseInfo.entries = courseInfo.entries ..
        "{name: " .. escapeJsonString(trailSteps[i]:GetSong():GetTranslitFullTitle()) ..
        ", length: " .. trailSteps[i]:GetSong():MusicLengthSeconds() ..
        ", artist: " .. escapeJsonString(trailSteps[i]:GetSong():GetTranslitArtist()) ..
        ", difficulty: " .. trailSteps[i]:GetSteps():GetMeter() .. "},"
  end

  -- Clean up entries format
  if courseInfo.entries:sub(-1) == "," then
    courseInfo.entries = courseInfo.entries:sub(1, -2)
  end
  courseInfo.entries = courseInfo.entries .. "]"

  -- Performance results
  local resultInfo = {
    score = FormatPercentScore(STATSMAN:GetCurStageStats():GetPlayerStageStats(player):GetPercentDancePoints()):gsub(
      "%%", ""),
    exscore = ("%.2f"):format(CalculateExScore(player)),
    grade = STATSMAN:GetCurStageStats():GetPlayerStageStats(player):GetGrade(),
    radar = getRadarData(player),
    passed = not STATSMAN:GetCurStageStats():GetPlayerStageStats(player):GetFailed(),
  }

  local lifebarInfo = getLifebarData(player)

  -- Combined result
  return {
    courseName = courseInfo.name,
    pack = courseInfo.pack,
    entries = courseInfo.entries,
    hash = courseInfo.hash,
    scripter = courseInfo.scripter,
    difficulty = courseInfo.difficulty,
    description = courseInfo.description,
    itgScore = resultInfo.score,
    exScore = resultInfo.exscore,
    grade = resultInfo.grade,
    passed = resultInfo.passed,
    lifebarInfo = lifebarInfo,
    style = style,
    modifiers = courseInfo.modifiers,
    radar = resultInfo.radar,
    npsInfo = getNPSData(player),
    usedAutoplay = not IsHumanPlayer(player),
    musicRate = SL.Global.ActiveModifiers and SL.Global.ActiveModifiers.MusicRate or 1,
    _arrowCloudBodyVersion = "1.2"
  }
end

-- ---------------------------------------------------------------------------------------------
-- Modal that displays the "resultImages" returned by a score submission response, with
-- left/right paging when there's more than one image (no paging controls for a single image).
-- Built once per player (see the "P1ACDialog"/"P2ACDialog" instances below) so P1 and P2 can
-- each show their own dialog independently in versus mode. Unlike the ITL/SRPG EventOverlay's
-- per-player panes (which position by GAMESTATE:GetNumSidesJoined()), this dialog's left/center/
-- right position is decided once, up front, by tryShowResultDialogs (in the
-- ScreenEvaluationStage/Nonstop registration below) after hearing back from every submitting
-- player -- a dialog is shown for the first time already in its final position (single visible
-- dialog centered, both split left/right) and never has to move afterward. Input
-- routing/dismissal for both instances is also owned by that registration
-- (DirectInputToACResultDialogCommand): either player's Back/Start/Select closes both dialogs
-- together, while MenuLeft/MenuRight paging stays scoped to the pressing player's own dialog.

local RESULT_DIALOG_SIDE_OFFSET = math.min(200, _screen.w/4)

-- Manual size tweak applied on top of the fit-to-bounds scale below, to compensate for the
-- theme's virtual-to-display scaling making result images render larger than intended.
-- Adjust this directly to make the dialog bigger/smaller; aspect ratio is always preserved.
local RESULT_IMAGE_MANUAL_SCALE = 0.7

-- Upper bound on the displayed image size (it's scaled down to fit within this, preserving
-- aspect ratio, but never scaled up past its native size).
local function ACImageDialogMaxSize()
  local maxW, maxH = 360, 440
  local marginW, marginH = 40, 40
  local w = math.min(_screen.w - marginW, maxW)
  local h = math.min(_screen.h - marginH, maxH)
  return w, h
end

local function createACResultImageDialogActor(name, player)
  -- Resizes the border/background quads to hug the actual on-screen image size (no extra
  -- padding), and repositions the counter/arrows relative to that size.
  local function layoutBoxToImage(box, w, h)
    local bw = 2

    local bg = box:GetChild("Background")
    if bg then bg:zoomto(w, h) end

    local top = box:GetChild("BorderTop")
    if top then top:xy(0, -(h / 2)):zoomto(w, bw) end

    local bottom = box:GetChild("BorderBottom")
    if bottom then bottom:xy(0, (h / 2)):zoomto(w, bw) end

    local left = box:GetChild("BorderLeft")
    if left then left:xy(-(w / 2), 0):zoomto(bw, math.max(h - 2 * bw, 0)) end

    local right = box:GetChild("BorderRight")
    if right then right:xy((w / 2), 0):zoomto(bw, math.max(h - 2 * bw, 0)) end

    local counter = box:GetChild("Counter")
    if counter then counter:xy(0, (h / 2) + 16) end

    local leftArrow = box:GetChild("LeftArrow")
    if leftArrow then leftArrow:xy(-(w / 2) - 22, 0) end

    local rightArrow = box:GetChild("RightArrow")
    if rightArrow then rightArrow:xy((w / 2) + 22, 0) end
  end

  local function applyContent(self)
    if not self.images or #self.images == 0 then return end

    local box = self:GetChild("Box")
    if not box then return end

    local image = box:GetChild("Image")
    local path = self.images[self.imageIndex]
    local eventPage = box:GetChild("EventPage")
    image:visible(type(path) == "string")
    eventPage:visible(type(path) == "table")
    local w, h = 0, 0
    if type(path) == "table" then
      eventPage:playcommand("SetPage", {Page=path})
      local scale = math.min(1, (_screen.w/2-24)/320)
      eventPage:zoom(scale)
      w, h = 320*scale, 340*scale
    elseif image and path and FILEMAN:DoesFileExist(path) then
      image:zoom(1)
      -- The same /Downloads/ path is reused across submissions (see downloadResultImages), and
      -- the engine's texture manager caches by texture ID, not file contents. Simply
      -- Load(path)-ing again -- even after a Load(nil) -- finds the previous texture in the
      -- manager's map and hands back the OLD pixels: RageTextureManager only deletes a texture
      -- the moment its refcount hits zero when DelayedTextureDelete=0, and with it set to 1 the
      -- texture just sits in the map, so players with that preference saw their first-ever
      -- result image on every later play (field reports, 2026-09).
      --
      -- The second argument to Sprite:Load becomes RageTextureID.AdditionalTextureHints, which
      -- is part of texture-ID identity. A per-batch token there makes each new set of downloads a
      -- distinct texture ID on the same filename, so the manager always re-reads the file, and it
      -- costs nothing on disk (there's no FILEMAN:Remove in Lua, so unique filenames would have
      -- piled up forever). The token must never contain a real hint keyword -- the engine matches
      -- "dither", "stretch", "mipmaps", "32bpp", "16bpp", "grayscale", "alphamap", "doubleres" by
      -- substring against filename..hints -- hence the neutral spelling below.
      image:Load(path, "?gen=" .. tostring(self.imageGeneration or 0))
      local maxW, maxH = ACImageDialogMaxSize()
      local iw, ih = image:GetWidth(), image:GetHeight()
      if iw and ih and iw > 0 and ih > 0 then
        local scale = math.min(maxW / iw, maxH / ih, 1) * RESULT_IMAGE_MANUAL_SCALE
        image:zoom(scale)
        w, h = iw * scale, ih * scale
      end
    end

    layoutBoxToImage(box, w, h)

    local multiple = #self.images > 1

    local counter = box:GetChild("Counter")
    if counter then
      counter:settext(multiple and (self.imageIndex .. " / " .. #self.images) or "")
      counter:diffusealpha(multiple and 1 or 0)
    end

    local leftArrow = box:GetChild("LeftArrow")
    local rightArrow = box:GetChild("RightArrow")
    if leftArrow then leftArrow:diffusealpha(multiple and 1 or 0) end
    if rightArrow then rightArrow:diffusealpha(multiple and 1 or 0) end
  end

  return Def.ActorFrame {
    Name = name,
    InitCommand = function(self)
      self.images = {}
      self.imageIndex = 1
      -- bumped per ShowDialog; see applyContent for why the texture ID has to change per batch
      self.imageGeneration = 0
      self:visible(false):draworder(200)
      self:xy(_screen.cx, _screen.cy)
    end,

    -- external API: mode is "center", "left", or "right". Instant, not tweened -- a dialog
    -- should always appear directly in its correct slot rather than visibly sliding into
    -- place. Only used for the rare case where this dialog is already showing alone and the
    -- other player's (slow, not dead) response arrives later, shifting this one over to make
    -- room (see tryShowResultDialogs) -- the normal simultaneous-arrival path never moves
    -- anything, since ShowDialogCommand computes the correct starting position itself.
    RepositionCommand = function(self, params)
      local mode = params and params.mode or "center"
      local x = _screen.cx
      if mode == "left" then
        x = _screen.cx - RESULT_DIALOG_SIDE_OFFSET
      elseif mode == "right" then
        x = _screen.cx + RESULT_DIALOG_SIDE_OFFSET
      end
      self:xy(x, _screen.cy)
    end,

    ResetDialogStateCommand = function(self)
      self.images = {}
      self.imageIndex = 1
      self:finishtweening():visible(false):diffusealpha(1)
    end,

    -- external API: show the dialog with a set of already-downloaded local image paths.
    -- params.mode ("center"/"left"/"right") sets the starting position -- set directly here
    -- (not via the tweened Reposition command) because it must happen in the same command as
    -- the alpha fade-in below: Reposition's own stoptweening() would otherwise race with (and
    -- often lose to) this command's stoptweening(), since calling stoptweening() twice on the
    -- same actor in the same instant cancels whichever tween was queued first.
    ShowDialogCommand = function(self, params)
      if not params or not params.images or #params.images == 0 then
        return
      end

      self.images = params.images
      self.imageIndex = 1
      -- New batch of downloads, new texture identity. Only here, not per applyContent: paging
      -- with Next/Prev within one batch should hit the cache, since those bytes haven't changed.
      self.imageGeneration = (self.imageGeneration or 0) + 1
      applyContent(self)

      local mode = params.mode or "center"
      local x = _screen.cx
      if mode == "left" then
        x = _screen.cx - RESULT_DIALOG_SIDE_OFFSET
      elseif mode == "right" then
        x = _screen.cx + RESULT_DIALOG_SIDE_OFFSET
      end
      self:xy(x, _screen.cy)

      self:visible(true)
      self:stoptweening():diffusealpha(0):linear(0.15):diffusealpha(1)
      self:GetChild("Snd"):play()
    end,

    NextImageCommand = function(self)
      if not self.images or #self.images <= 1 then return end
      self.imageIndex = (self.imageIndex % #self.images) + 1
      applyContent(self)
    end,

    PrevImageCommand = function(self)
      if not self.images or #self.images <= 1 then return end
      self.imageIndex = self.imageIndex - 1
      if self.imageIndex < 1 then self.imageIndex = #self.images end
      applyContent(self)
    end,

    HideCommand = function(self)
      self:stoptweening():linear(0.15):diffusealpha(0)
      self:sleep(0.16):queuecommand("AfterHide")
    end,

    AfterHideCommand = function(self)
      self:visible(false)
      self.images = {}
      self.imageIndex = 1
    end,

    -- sfx (re-use prompt sound)
    LoadActor(THEME:GetPathS("", "_prompt")) .. {
      Name = "Snd",
      IsAction = true,
      InitCommand = function(self) end,
    },

    -- content box; Background/Border sizes are set dynamically (see layoutBoxToImage) to hug
    -- whatever image is currently displayed rather than a fixed oversized panel. Note: there is
    -- deliberately no per-dialog full-screen dim quad here -- a single shared one is owned by
    -- the ScreenEvaluationStage/Nonstop registration (see tryShowResultDialogs) so two
    -- simultaneously-visible dialogs (P1+P2) never stack two dim quads and double-darken the
    -- screen.
    Def.ActorFrame {
      Name = "Box",

      Def.Quad {
        Name = "Background",
        InitCommand = function(self) self:zoomto(0, 0):diffuse(0, 0, 0, 0.9) end
      },

      -- the result image itself; Texture is swapped at runtime via Image:Load(path). Drawn
      -- before the border quads below so the border remains visible as an outline on top of
      -- the image's edge, rather than being covered by it.
      Def.Sprite {
        Name = "Image",
        InitCommand = function(self) self:xy(0, 0) end
      },

      Def.Quad {
        Name = "BorderTop",
        InitCommand = function(self) self:halign(0.5):valign(0):zoomto(0, 2):diffuse(1, 1, 1, 1) end
      },
      Def.Quad {
        Name = "BorderBottom",
        InitCommand = function(self) self:halign(0.5):valign(1):zoomto(0, 2):diffuse(1, 1, 1, 1) end
      },
      Def.Quad {
        Name = "BorderLeft",
        InitCommand = function(self) self:halign(0):valign(0.5):zoomto(2, 0):diffuse(1, 1, 1, 1) end
      },
      Def.Quad {
        Name = "BorderRight",
        InitCommand = function(self) self:halign(1):valign(0.5):zoomto(2, 0):diffuse(1, 1, 1, 1) end
      },

      LoadActor("/" .. THEME:GetCurrentThemeDirectory():gsub("^/+", "") .. "Modules/ArrowCloud/EventPage.lua"),

      -- "n / total" page counter, only shown when there's more than one page
      LoadFont("Common" .. " Normal") .. {
        Name = "Counter",
        InitCommand = function(self)
          self:halign(0.5)
          self:zoom(0.6)
          self:diffuse(1, 1, 1, 1)
          self:diffusealpha(0)
          self:settext("")
        end
      },

      -- Left/right paging controls, only shown when there's more than one image. Matches the
      -- ITL/SRPG EventOverlay and ACLeaderboard's "PaneIcons" convention: the &MENULEFT;/
      -- &MENURiGHT; markers (not literal glyphs) resolve to real triangle-icon codepoints via
      -- the engine's font-alias system, and are available in any font since every font imports
      -- "Common default" -- a literal arrow character isn't mapped in any font here and falls
      -- back to the theme's "missing glyph" box. Deliberately hardcoded to "Common" rather than
      -- ThemePrefs.Get("ThemeFont") like EventOverlay/ACLeaderboard do -- ThemeFont is a custom
      -- theme preference row that isn't guaranteed to exist on every deployment, and
      -- ThemePrefs.Get() returning nil there breaks LoadFont's concatenation at module load
      -- time (matching this file's existing convention elsewhere, e.g. the Counter font above).
      LoadFont("Common" .. " Normal") .. {
        Name = "LeftArrow",
        Text = "&MENULEFT;",
        InitCommand = function(self)
          self:halign(0.5)
          self:zoom(0.8)
          self:diffuse(1, 1, 1, 1)
          self:diffusealpha(0)
        end,
        OnCommand = function(self) self:queuecommand("Bounce") end,
        BounceCommand = function(self)
          self:decelerate(0.5):addx(-6):accelerate(0.5):addx(6)
          self:queuecommand("Bounce")
        end,
      },
      LoadFont("Common" .. " Normal") .. {
        Name = "RightArrow",
        Text = "&MENURiGHT;",
        InitCommand = function(self)
          self:halign(0.5)
          self:zoom(0.8)
          self:diffuse(1, 1, 1, 1)
          self:diffusealpha(0)
        end,
        OnCommand = function(self) self:queuecommand("Bounce") end,
        BounceCommand = function(self)
          self:decelerate(0.5):addx(6):accelerate(0.5):addx(-6)
          self:queuecommand("Bounce")
        end,
      },
    }
  }
end

-- Shows each player's result-image dialog the first time they have images ready, in its final
-- position, once we've heard back (see self.pendingResultResponses) from everyone who's
-- actually submitting this round -- so a dialog normally appears already in its correct spot
-- and never has to move afterward (the one exception: see the Reposition branches below).
-- Tracks "already handled" per player (self.resultDialogShown, permanent for the visit) rather
-- than a single one-shot flag or self.resultDialogVisible (which the dismiss handler resets),
-- so this can be called again later without re-showing a dialog the player already closed.
-- `force` bypasses the "wait for everyone" check as a safety net in case some response never
-- comes back.
local function tryShowResultDialogs(self, force)
  if not force and next(self.pendingResultResponses) ~= nil then return end

  local p1Paths = self.pendingResultImages.P1
  local p2Paths = self.pendingResultImages.P2
  local p1Has = p1Paths and #p1Paths > 0
  local p2Has = p2Paths and #p2Paths > 0
  -- "Handled" (self.resultDialogShown) means "already shown at least once this visit" and is
  -- permanent -- unlike self.resultDialogVisible (which the dismiss handler resets to false
  -- the moment the player closes it), it must NOT flip back once set, or a later call here
  -- (e.g. the force-timeout, or the other player's response arriving) would see "has images,
  -- not shown" and pop the just-dismissed dialog back up.
  local p1Handled = self.resultDialogShown.P1
  local p2Handled = self.resultDialogShown.P2

  -- Nothing new to do: nobody has images, or whoever does has already been handled.
  -- Per-player (not a single one-shot flag) so a force-timeout rescuing one player's dialog
  -- can't permanently block the other's later, genuinely-successful response from showing.
  if (not p1Has or p1Handled) and (not p2Has or p2Handled) then
    return
  end

  -- Once this call resolves, will both players simultaneously have a dialog on screen? A
  -- player only counts if they're about to be freshly shown, or are still currently visible
  -- (not one who was shown and already dismissed).
  local p1WillBeUp = (p1Has and not p1Handled) or self.resultDialogVisible.P1
  local p2WillBeUp = (p2Has and not p2Handled) or self.resultDialogVisible.P2
  local bothWillBeVisible = p1WillBeUp and p2WillBeUp

  if p1Has and not p1Handled then
    local dialog = self:GetChild("P1ACDialog")
    if dialog then
      self.resultDialogShown.P1 = true
      self.resultDialogVisible.P1 = true
      dialog:playcommand("ShowDialog", { images = p1Paths, mode = bothWillBeVisible and "left" or "center" })
    end
  elseif self.resultDialogVisible.P1 and bothWillBeVisible then
    -- P1 was already showing alone (centered) and P2's dialog is about to join it -- shift P1
    -- over to make room. Only reachable via the force-timeout rescuing one player while the
    -- other's response is merely slow, not dead -- rare enough that a position change here
    -- (unlike the normal simultaneous-arrival path) is an acceptable tradeoff for not silently
    -- dropping the second player's dialog.
    local dialog = self:GetChild("P1ACDialog")
    if dialog then dialog:playcommand("Reposition", { mode = "left" }) end
  end

  if p2Has and not p2Handled then
    local dialog = self:GetChild("P2ACDialog")
    if dialog then
      self.resultDialogShown.P2 = true
      self.resultDialogVisible.P2 = true
      dialog:playcommand("ShowDialog", { images = p2Paths, mode = bothWillBeVisible and "right" or "center" })
    end
  elseif self.resultDialogVisible.P2 and bothWillBeVisible then
    local dialog = self:GetChild("P2ACDialog")
    if dialog then dialog:playcommand("Reposition", { mode = "right" }) end
  end

  self:playcommand("DirectInputToACResultDialog")
  local dim = self:GetChild("ResultDialogDim")
  if dim then dim:visible(true) end
end

-- Module registration and event handlers
local moduleRegistration = {}

moduleRegistration["ScreenEvaluationStage"] = Def.ActorFrame {
  InitCommand = function(self)
    self.waiting = { P1 = false, P2 = false }
    self.resultDialogVisible = { P1 = false, P2 = false }
    self.resultDialogShown = { P1 = false, P2 = false }
    self.pendingResultResponses = {}
    self.pendingResultImages = {}
    self.resultDialogInputHandler = nil
    self.armed = false
  end,

  -- The real "we've left this screen" signal: this module's ActorFrame lives
  -- permanently in ScreenSystemLayer (see Modules/README.md / ScreenSystemLayer
  -- overlay.lua's LoadModules()) and there is no reliable "Off" broadcast wired up
  -- for it -- ModuleCommand only fires while this screen is current, but nothing
  -- ever un-arms it once it has fired once. Without this, after this module has
  -- been armed at least once, it stays armed forever and starts reacting to the
  -- *other* module's (Stage/Nonstop) submission broadcasts again -- ScreenChanged
  -- is broadcast globally on every screen transition, so listen for it directly
  -- rather than relying on OffCommand.
  ScreenChangedMessageCommand = function(self)
    if not self.armed then return end
    local screen = SCREENMAN:GetTopScreen()
    if not screen or screen:GetName() ~= "ScreenEvaluationStage" then
      self.armed = false
      -- Release any input redirection left over if we're leaving mid-dialog
      -- (e.g. a restart bypassing the normal dismiss path).
      self:playcommand("DirectInputToEngineFromResultDialog")
    end
  end,

  ModuleCommand = function(self)
    -- Cancel any sleep()/queuecommand() chain still pending from a previous visit (e.g.
    -- ForceShowResultDialogs, RetryPending queued below) before queuing this visit's own --
    -- otherwise a stale one could fire later against this visit's freshly-reset state.
    self:stoptweening()

    -- Mark this module as the one actually driving this Evaluation-screen visit.
    -- ScreenEvaluationStage and ScreenEvaluationNonstop's actors both live
    -- permanently in ScreenSystemLayer (only one of them gets ModuleCommand fired
    -- per visit, depending on which screen is current), but MESSAGEMAN:Broadcast
    -- is global -- both modules' ArrowCloudSubmitResultMessageCommand handlers
    -- would otherwise react to the *other* module's submission broadcast, each
    -- downloading/showing their own dialog for the same player.
    self.armed = true
    -- reset dialog visibility guards on each screen entry
    self.resultDialogVisible = { P1 = false, P2 = false }
    self.resultDialogShown = { P1 = false, P2 = false }
    self.pendingResultResponses = {}
    self.pendingResultImages = {}

    -- Defensively release input redirection left over from a previous visit. Restarting the
    -- song (e.g. Ctrl+R) while the result dialog was open skips both the dismiss handler and
    -- OffCommand -- the only two places that normally call DirectInputToEngineFromResultDialog
    -- -- leaving set_input_redirected(true) stuck forever and soft-locking every later
    -- Evaluation screen's input (nothing, including Back, gets through). Since that flag isn't
    -- reliably reset on the way out in every case, reset it defensively on the way in instead.
    if self.resultDialogInputHandler then
      local top = SCREENMAN:GetTopScreen()
      if top then top:RemoveInputCallback(self.resultDialogInputHandler) end
      self.resultDialogInputHandler = nil
    end
    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, false)
    end

    -- Reset dialog state to prevent persistence from previous visits
    for _, pn in ipairs({ "P1", "P2" }) do
      local dialog = self:GetChild(pn .. "ACDialog")
      if dialog then
        dialog:playcommand("ResetDialogState")
      end
    end

    -- Clear previous texts
    local p1Text = self:GetChild("ACSubmitP1")
    local p2Text = self:GetChild("ACSubmitP2")
    local p1ErrMsg = self:GetChild("ACErrorP1")
    local p2ErrMsg = self:GetChild("ACErrorP2")
    local p1Pending = self:GetChild("ACPendingP1")
    local p2Pending = self:GetChild("ACPendingP2")
    if p1Text then p1Text:settext("") end
    if p2Text then p2Text:settext("") end
    if p1ErrMsg then p1ErrMsg:settext("") end
    if p2ErrMsg then p2ErrMsg:settext("") end
    if p1Pending then p1Pending:stoptweening():settext(""):diffusealpha(1):diffusecolor({ 1, 0.8, 0.2, 1 }) end
    if p2Pending then p2Pending:stoptweening():settext(""):diffusealpha(1):diffusecolor({ 1, 0.8, 0.2, 1 }) end
    self.waiting = { P1 = false, P2 = false }

    local style = GAMESTATE:GetCurrentStyle():GetName()
    if style == "versus" then
      style = "single"
    end

    local players = GAMESTATE:GetHumanPlayers()

    -- Determine eligibility for everyone first, and register anyone we're about to submit for
    -- as "pending a response" (self.pendingResultResponses) BEFORE firing any requests. Arrow
    -- Cloud responses can come back near-instantly -- if players were registered one at a time
    -- in the same loop that fires sendScoreData, a fast response for the first player could
    -- arrive and be processed (see tryShowResultDialogs) before the loop even reached the
    -- second player, prematurely treating "everyone's responded" as just the first player.
    local toSubmit = {}
    for _, player in ipairs(players) do
      local pn = ToEnumShortString(player)
      local pendingLabel = (pn == "P1") and p1Pending or p2Pending

      -- Show initial pending count for this player
      if ENABLE_PENDING_SCORES then
        local pendingCount = countPendingScores(player)
        if pendingCount > 0 and pendingLabel then
          pendingLabel:settext(formatPendingText(pendingCount))
          pendingLabel:diffusecolor(pendingLabelColor(pendingCount))
        end
      end

      local profileCfg = readApiKey(player)
      local eligibility = ArrowCloud.isEligible(player, { allowAutoplay = profileCfg.allowAutoplay })
      local apiKey = profileCfg.apiKey

      if apiKey ~= nil and apiKey ~= "" and eligibility.ok then
        self.pendingResultResponses[pn] = true
        toSubmit[#toSubmit + 1] = { player = player, pn = pn, apiKey = apiKey }
      else
        local label = (pn == "P1") and p1Text or p2Text
        if apiKey ~= nil and not eligibility.ok then
          if label then label:settext("❌ Arrow Cloud") end
          debugPrint("Skipping submission (ineligible)")
        end

        if apiKey == nil or apiKey == "" then
          debugPrint("No API key configured for " .. pn)
        end
      end
    end

    for _, sub in ipairs(toSubmit) do
      local pn = sub.pn
      local player = sub.player
      local label = (pn == "P1") and p1Text or p2Text
      if label then label:settext("Arrow Cloud: submitting…") end
      self.waiting[pn] = true
      local data = buildSongResultData(player, style)
      local hash = tostring(SL[pn].Streams.Hash)
      sendScoreData(data, sub.apiKey, hash, player)
    end

    -- After normal submissions, retry pending scores
    self:sleep(1):queuecommand("RetryPending")
    -- Safety net: if some response never comes back (dropped connection, etc.),
    -- don't leave a player who DID get a response stuck waiting forever.
    self:sleep(15):queuecommand("ForceShowResultDialogs")
  end,

  ForceShowResultDialogsCommand = function(self)
    if not self.armed then return end
    tryShowResultDialogs(self, true)
  end,

  RetryPendingCommand = function(self)
    local p1Pending = self:GetChild("ACPendingP1")
    local p2Pending = self:GetChild("ACPendingP2")

    local players = GAMESTATE:GetHumanPlayers()
    for _, player in ipairs(players) do
      local pn = ToEnumShortString(player)
      local pendingLabel = (pn == "P1") and p1Pending or p2Pending

      retryPendingScores(player, function(successCount, isComplete)
        local remainingCount = countPendingScores(player)

        if remainingCount == 0 and successCount > 0 then
          -- All scores submitted successfully
          if pendingLabel then
            pendingLabel:stoptweening()
            pendingLabel:settext("✔ All scores submitted")
            pendingLabel:diffusecolor({ 0.2, 1, 0.2, 1 }) -- Green
            pendingLabel:diffusealpha(1)
            if isComplete then
              pendingLabel:sleep(3):smooth(0.5):diffusealpha(0)
            end
          end
        elseif remainingCount > 0 then
          -- Update count after each score is processed
          if pendingLabel then
            pendingLabel:stoptweening()
            pendingLabel:diffusecolor(pendingLabelColor(remainingCount))
            pendingLabel:diffusealpha(1)
            pendingLabel:settext(formatPendingText(remainingCount))
          end
        end
      end)
    end
  end,

  ArrowCloudSubmitResultMessageCommand = function(self, params)
    if not params or not params.player then return end
    if not self.armed then return end
    if updateRetryStatus(self, params) then return end
    local pn = params.player

    local label = self:GetChild(pn == "P1" and "ACSubmitP1" or "ACSubmitP2")
    local errLabel = self:GetChild(pn == "P1" and "ACErrorP1" or "ACErrorP2")
    local pendingLabel = self:GetChild(pn == "P1" and "ACPendingP1" or "ACPendingP2")

    if not label then return end
    if self.waiting[pn] then
      label:settext(params.ok and "✔ Arrow Cloud" or "❌ Arrow Cloud")
      if errLabel then errLabel:settext("") end

      if not params.ok and params.canRetry then
        errLabel:settext("Submission failed. Press F5 to retry.")
      elseif not params.ok and params.status == 401 then
        errLabel:settext("Status: 401. Check your API key.")
      elseif not params.ok and params.status == 0 then
        errLabel:settext("You are offline.")
      elseif not params.ok then
        errLabel:settext("Status: " .. tostring(params.status) .. ". " .. (params.message or "Unknown error."))
      end

      -- Always refresh pending count after any submission result (success or failure)
      -- New failures add pending scores; the count may have changed
      if ENABLE_PENDING_SCORES and pendingLabel then
        local player = (pn == "P1") and PLAYER_1 or PLAYER_2
        local pendingCount = countPendingScores(player)
        if pendingCount > 0 then
          pendingLabel:stoptweening()
          pendingLabel:diffusecolor({ 1, 0.8, 0.2, 1 }) -- Yellow/orange
          pendingLabel:diffusealpha(1)
          local pendingText = pendingCount .. " pending score" .. (pendingCount == 1 and "" or "s")
          pendingLabel:settext(pendingText)
        end
      end

      self.waiting[pn] = false
    end
    -- Download this player's result images (if any), but don't show anything yet --
    -- wait until every submitting player's response has come in (see tryShowResultDialogs)
    -- so the final single-vs-both layout is known before anything is shown, and no dialog
    -- ever has to visibly move after first appearing.
    if type(params.responseData) == "table" then
      local player = (pn == "P1") and PLAYER_1 or PLAYER_2
      resultPages(params.responseData, player, function(paths, imageError)
        if imageError and errLabel then errLabel:settext(imageError) end
        self.pendingResultImages[pn] = paths
        self.pendingResultResponses[pn] = nil
        tryShowResultDialogs(self)
      end)
    else
      self.pendingResultResponses[pn] = nil
      tryShowResultDialogs(self)
    end
  end,

  -- Handle pending scores at capacity
  ArrowCloudPendingFullMessageCommand = function(self, params)
    if not self.armed then return end
    if not params or not params.player then return end
    local pn = params.player
    local pendingLabel = self:GetChild(pn == "P1" and "ACPendingP1" or "ACPendingP2")
    if pendingLabel then
      pendingLabel:settext("Pending scores full (" .. MAX_PENDING_SCORES .. "). Connect to submit.")
      pendingLabel:diffusecolor({ 1, 0.3, 0.3, 1 }) -- Red for error
    end
  end,

  -- Route Back/Start/Select/MenuLeft/MenuRight to whichever player's result-image
  -- dialog is currently visible. There is no per-player input-redirection primitive
  -- in this engine, so redirection covers both players (same as EventOverlay/
  -- ACLoginModal elsewhere in this file) while either dialog is open; each event is
  -- still scoped to the correct dialog instance via event.PlayerNumber. Deliberately
  -- self-contained -- no dependency on any other theme file -- so this module keeps working
  -- if dropped into a different theme that has no equivalent of this one's pane-cycling/
  -- event-overlay input handling to coordinate with.
  DirectInputToACResultDialogCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if not top then return end

    -- Opportunistic theme-specific enhancement: if this exact theme's ScreenEvaluation
    -- common/default.lua is present (it isn't guaranteed to be -- this module needs to keep
    -- working without it), ask it to also stop its own pane-cycling/event-overlay input
    -- handling from reacting while we're up, so MenuLeft/MenuRight can't silently cycle the
    -- panes behind our dialog. Everything below (redirection + our own callback) works
    -- correctly with or without this.
    setResultDialogInput(top, true)

    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, true)
    end

    if self.resultDialogInputHandler then return end

    self.resultDialogInputHandler = function(event)
      if not (self.resultDialogVisible.P1 or self.resultDialogVisible.P2) then return false end

      -- Re-assert input redirection on every event while a dialog is open, not just when
      -- first showing it. set_input_redirected only gates this engine's own native "advance
      -- past this screen" handling for a given input event -- confirmed via engine source
      -- (ScreenManager::Input checks get_input_redirected before calling the native
      -- Screen::Input path, then always calls PassInputToLua regardless) -- it does NOT stop
      -- other registered Lua input callbacks (e.g. a host theme's own pane-cycling or event-
      -- overlay handlers) from also reacting to the same event and flipping redirection back
      -- off themselves. Screen::PassInputToLua *does* stop calling further callbacks once one
      -- returns true, but the iteration order is keyed by each Lua closure's raw memory
      -- address (std::map<const void*, LuaReference>), which is unpredictable and outside
      -- this module's control -- so this can't rely on running (or "winning") first. What it
      -- CAN rely on: every callback for a given event still runs synchronously within that
      -- same pass, so unconditionally restoring redirection here guarantees it's back on
      -- before the *next* event (e.g. this same button's release) is evaluated, regardless of
      -- what any other callback just did to it. (One residual, module-only limitation: this
      -- can't stop another callback's own side effects, like a pane silently cycling behind
      -- our fully-opaque dialog -- only that a dismiss press can no longer also fall through
      -- and exit the underlying screen.)
      for player in ivalues(PlayerNumber) do
        SCREENMAN:set_input_redirected(player, true)
      end

      if not event or not event.PlayerNumber then return false end
      if event.type ~= "InputEventType_FirstPress" then return false end

      local gbtn = event.GameButton

      -- Either player closes both dialogs at once, regardless of whose is visible.
      if gbtn == "Back" or gbtn == "Start" or gbtn == "Select" then
        for _, pn in ipairs({ "P1", "P2" }) do
          if self.resultDialogVisible[pn] then
            local dlg = self:GetChild(pn .. "ACDialog")
            if dlg then dlg:queuecommand("Hide") end
            self.resultDialogVisible[pn] = false
          end
        end
        local dim = self:GetChild("ResultDialogDim")
        if dim then dim:visible(false) end
        self:playcommand("DirectInputToEngineFromResultDialog")
        return true
      end

      -- Paging stays scoped to the pressing player's own dialog.
      local eventPn = ToEnumShortString(event.PlayerNumber)
      if not self.resultDialogVisible[eventPn] then return false end

      local dialog = self:GetChild(eventPn .. "ACDialog")
      if not dialog then return false end

      if gbtn == "MenuRight" then
        dialog:queuecommand("NextImage")
        return true
      elseif gbtn == "MenuLeft" then
        dialog:queuecommand("PrevImage")
        return true
      end

      return false
    end

    top:AddInputCallback(self.resultDialogInputHandler)
  end,

  DirectInputToEngineFromResultDialogCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if top and self.resultDialogInputHandler then
      top:RemoveInputCallback(self.resultDialogInputHandler)
    end
    self.resultDialogInputHandler = nil
    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, false)
    end

    -- Restore the opportunistic theme-specific enhancement's state too, if present (see
    -- DirectInputToACResultDialogCommand above).
    setResultDialogInput(top, false)
  end,

  -- Clean up dialog state when leaving the screen
  OffCommand = function(self)
    self.armed = false
    for _, pn in ipairs({ "P1", "P2" }) do
      local dialog = self:GetChild(pn .. "ACDialog")
      if dialog then
        dialog:playcommand("ResetDialogState")
      end
    end
    self:playcommand("DirectInputToEngineFromResultDialog")
    local dim = self:GetChild("ResultDialogDim")
    if dim then dim:visible(false) end
  end,

  LoadFont("Common Normal") .. {
    Name = "ACSubmitP1",
    InitCommand = function(self)
      self:xy(10, _screen.h - 48):zoom(0.6):halign(0)
      self:settext("")
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACSubmitP2",
    InitCommand = function(self)
      self:xy(_screen.w - 10, _screen.h - 48):zoom(0.6):halign(1)
      self:settext("")
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACErrorP1",
    InitCommand = function(self)
      self:xy(10, _screen.h - 64):zoom(0.5):halign(0)
      self:settext("")
      self:diffusecolor({ 1, 1, 1, 1 })
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACErrorP2",
    InitCommand = function(self)
      self:xy(_screen.w - 10, _screen.h - 64):zoom(0.5):halign(1)
      self:settext("")
      self:diffusecolor({ 1, 1, 1, 1 })
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACPendingP1",
    InitCommand = function(self)
      self:xy(10, _screen.h - 80):zoom(0.5):halign(0)
      self:settext("")
      self:diffusecolor({ 1, 0.8, 0.2, 1 }) -- Yellow/orange for pending
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACPendingP2",
    InitCommand = function(self)
      self:xy(_screen.w - 10, _screen.h - 80):zoom(0.5):halign(1)
      self:settext("")
      self:diffusecolor({ 1, 0.8, 0.2, 1 }) -- Yellow/orange for pending
    end
  },

  -- Single shared full-screen dim quad behind both per-player dialogs (see
  -- tryShowResultDialogs) -- avoids stacking two dim quads if both were ever
  -- visible at once.
  Def.Quad {
    Name = "ResultDialogDim",
    InitCommand = function(self)
      self:FullScreen():diffuse(0, 0, 0, 0.75):draworder(199):visible(false)
    end
  },

  -- per-player dialog overlays used after submission
  createACResultImageDialogActor("P1ACDialog", PLAYER_1),
  createACResultImageDialogActor("P2ACDialog", PLAYER_2)
}

moduleRegistration["ScreenEvaluationNonstop"] = Def.ActorFrame {
  InitCommand = function(self)
    self.waiting = { P1 = false, P2 = false }
    self.resultDialogVisible = { P1 = false, P2 = false }
    self.resultDialogShown = { P1 = false, P2 = false }
    self.pendingResultResponses = {}
    self.pendingResultImages = {}
    self.resultDialogInputHandler = nil
    self.armed = false
  end,

  -- The real "we've left this screen" signal: this module's ActorFrame lives
  -- permanently in ScreenSystemLayer (see Modules/README.md / ScreenSystemLayer
  -- overlay.lua's LoadModules()) and there is no reliable "Off" broadcast wired up
  -- for it -- ModuleCommand only fires while this screen is current, but nothing
  -- ever un-arms it once it has fired once. Without this, after this module has
  -- been armed at least once, it stays armed forever and starts reacting to the
  -- *other* module's (Stage/Nonstop) submission broadcasts again -- ScreenChanged
  -- is broadcast globally on every screen transition, so listen for it directly
  -- rather than relying on OffCommand.
  ScreenChangedMessageCommand = function(self)
    if not self.armed then return end
    local screen = SCREENMAN:GetTopScreen()
    if not screen or screen:GetName() ~= "ScreenEvaluationNonstop" then
      self.armed = false
      -- Release any input redirection left over if we're leaving mid-dialog
      -- (e.g. a restart bypassing the normal dismiss path).
      self:playcommand("DirectInputToEngineFromResultDialog")
    end
  end,

  ModuleCommand = function(self)
    -- Cancel any sleep()/queuecommand() chain still pending from a previous visit (e.g.
    -- ForceShowResultDialogs, RetryPending queued below) before queuing this visit's own --
    -- otherwise a stale one could fire later against this visit's freshly-reset state.
    self:stoptweening()

    -- Mark this module as the one actually driving this Evaluation-screen visit.
    -- ScreenEvaluationStage and ScreenEvaluationNonstop's actors both live
    -- permanently in ScreenSystemLayer (only one of them gets ModuleCommand fired
    -- per visit, depending on which screen is current), but MESSAGEMAN:Broadcast
    -- is global -- both modules' ArrowCloudSubmitResultMessageCommand handlers
    -- would otherwise react to the *other* module's submission broadcast, each
    -- downloading/showing their own dialog for the same player.
    self.armed = true
    -- reset dialog visibility guards on each screen entry
    self.resultDialogVisible = { P1 = false, P2 = false }
    self.resultDialogShown = { P1 = false, P2 = false }
    self.pendingResultResponses = {}
    self.pendingResultImages = {}

    -- Defensively release input redirection left over from a previous visit. Restarting the
    -- song (e.g. Ctrl+R) while the result dialog was open skips both the dismiss handler and
    -- OffCommand -- the only two places that normally call DirectInputToEngineFromResultDialog
    -- -- leaving set_input_redirected(true) stuck forever and soft-locking every later
    -- Evaluation screen's input (nothing, including Back, gets through). Since that flag isn't
    -- reliably reset on the way out in every case, reset it defensively on the way in instead.
    if self.resultDialogInputHandler then
      local top = SCREENMAN:GetTopScreen()
      if top then top:RemoveInputCallback(self.resultDialogInputHandler) end
      self.resultDialogInputHandler = nil
    end
    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, false)
    end

    -- Reset dialog state to prevent persistence from previous visits
    for _, pn in ipairs({ "P1", "P2" }) do
      local dialog = self:GetChild(pn .. "ACDialog")
      if dialog then
        dialog:playcommand("ResetDialogState")
      end
    end

    local p1Text = self:GetChild("ACSubmitP1")
    local p2Text = self:GetChild("ACSubmitP2")
    local p1ErrMsg = self:GetChild("ACErrorP1")
    local p2ErrMsg = self:GetChild("ACErrorP2")
    local p1Pending = self:GetChild("ACPendingP1")
    local p2Pending = self:GetChild("ACPendingP2")
    if p1Text then p1Text:settext("") end
    if p2Text then p2Text:settext("") end
    if p1ErrMsg then p1ErrMsg:settext("") end
    if p2ErrMsg then p2ErrMsg:settext("") end
    if p1Pending then p1Pending:stoptweening():settext(""):diffusealpha(1):diffusecolor({ 1, 0.8, 0.2, 1 }) end
    if p2Pending then p2Pending:stoptweening():settext(""):diffusealpha(1):diffusecolor({ 1, 0.8, 0.2, 1 }) end

    local fixed = GAMESTATE:GetCurrentCourse():AllSongsAreFixed()
    local autogen = GAMESTATE:GetCurrentCourse():IsAutogen()
    local endless = GAMESTATE:GetCurrentCourse():IsEndless()

    -- Only process fixed, non-autogen, non-endless courses
    if fixed and not autogen and not endless then
      self.waiting = { P1 = false, P2 = false }

      local style = GAMESTATE:GetCurrentStyle():GetName()
      if style == "versus" then
        style = "single"
      end

      local players = GAMESTATE:GetHumanPlayers()

      -- Determine eligibility for everyone first, and register anyone we're about to submit
      -- for as "pending a response" (self.pendingResultResponses) BEFORE firing any requests --
      -- see the matching comment in ScreenEvaluationStage's ModuleCommand for why (a fast
      -- response for the first player could otherwise be processed before the loop even
      -- reaches the second player).
      local toSubmit = {}
      for _, player in ipairs(players) do
        local pn = ToEnumShortString(player)
        local pendingLabel = (pn == "P1") and p1Pending or p2Pending

        -- Show initial pending count for this player
        if ENABLE_PENDING_SCORES then
          local pendingCount = countPendingScores(player)
          if pendingCount > 0 and pendingLabel then
            pendingLabel:settext(formatPendingText(pendingCount))
            pendingLabel:diffusecolor(pendingLabelColor(pendingCount))
          end
        end

        local profileCfg = readApiKey(player)
        -- Ignore the course restriction for nonstop; reuse other checks.
        local eligibility = ArrowCloud.isEligible(player,
          { ignoreCourse = true, allowAutoplay = profileCfg.allowAutoplay })

        local apiKey = profileCfg.apiKey
        if eligibility.ok and apiKey ~= nil and apiKey ~= "" then
          self.pendingResultResponses[pn] = true
          toSubmit[#toSubmit + 1] = { player = player, pn = pn, apiKey = apiKey }
        else
          if apiKey ~= nil and not eligibility.ok then
            local label = (pn == "P1") and p1Text or p2Text
            if label then label:settext("❌ Arrow Cloud") end
            debugPrint("Skipping course submission (ineligible)")
          end
          if apiKey == nil or apiKey == "" then
            debugPrint("No API key configured for " .. pn)
          end
        end
      end

      for _, sub in ipairs(toSubmit) do
        local pn = sub.pn
        local player = sub.player
        local label = (pn == "P1") and p1Text or p2Text
        if label then label:settext("Arrow Cloud: submitting…") end
        self.waiting[pn] = true
        local data = buildCourseResultData(player, style)
        local course = GAMESTATE:GetCurrentCourse()
        local hash = BinaryToHex(CRYPTMAN:SHA1File(course:GetCourseDir())):sub(1, 16)
        sendScoreData(data, sub.apiKey, hash, player)
      end
    end

    -- After normal submissions, retry pending scores
    self:sleep(1):queuecommand("RetryPending")
    -- Safety net: if some response never comes back (dropped connection, etc.),
    -- don't leave a player who DID get a response stuck waiting forever.
    self:sleep(15):queuecommand("ForceShowResultDialogs")
  end,

  ForceShowResultDialogsCommand = function(self)
    if not self.armed then return end
    tryShowResultDialogs(self, true)
  end,

  RetryPendingCommand = function(self)
    local p1Pending = self:GetChild("ACPendingP1")
    local p2Pending = self:GetChild("ACPendingP2")

    local players = GAMESTATE:GetHumanPlayers()
    for _, player in ipairs(players) do
      local pn = ToEnumShortString(player)
      local pendingLabel = (pn == "P1") and p1Pending or p2Pending

      retryPendingScores(player, function(successCount, isComplete)
        local remainingCount = countPendingScores(player)

        if remainingCount == 0 and successCount > 0 then
          -- All scores submitted successfully
          if pendingLabel then
            pendingLabel:stoptweening()
            pendingLabel:settext("✔ All scores submitted")
            pendingLabel:diffusecolor({ 0.2, 1, 0.2, 1 }) -- Green
            pendingLabel:diffusealpha(1)
            if isComplete then
              pendingLabel:sleep(3):smooth(0.5):diffusealpha(0)
            end
          end
        elseif remainingCount > 0 then
          -- Update count after each score is processed
          if pendingLabel then
            pendingLabel:stoptweening()
            pendingLabel:diffusealpha(1)
            pendingLabel:settext(formatPendingText(remainingCount))
            pendingLabel:diffusecolor(pendingLabelColor(remainingCount))
          end
        end
      end)
    end
  end,

  ArrowCloudSubmitResultMessageCommand = function(self, params)
    if not params or not params.player then return end
    if not self.armed then return end
    if updateRetryStatus(self, params) then return end
    local pn = params.player
    local label = self:GetChild(pn == "P1" and "ACSubmitP1" or "ACSubmitP2")
    local errLabel = self:GetChild(pn == "P1" and "ACErrorP1" or "ACErrorP2")
    local pendingLabel = self:GetChild(pn == "P1" and "ACPendingP1" or "ACPendingP2")
    if not label then return end
    if self.waiting[pn] then
      label:settext(params.ok and "✔ Arrow Cloud" or "❌ Arrow Cloud")
      if errLabel then errLabel:settext("") end

      if not params.ok and params.canRetry then
        if errLabel then errLabel:settext("Submission failed. Press F5 to retry.") end
      elseif not params.ok and params.status == 401 then
        if errLabel then errLabel:settext("Status: 401. Check your API key.") end
      elseif not params.ok and params.status == 0 then
        if errLabel then errLabel:settext("You are offline.") end
      elseif not params.ok then
        if errLabel then errLabel:settext("Status: " .. tostring(params.status) .. ". " .. (params.message or "Unknown error.")) end
      end

      -- Always refresh pending count after any submission result (success or failure)
      if ENABLE_PENDING_SCORES and pendingLabel then
        local player = (pn == "P1") and PLAYER_1 or PLAYER_2
        local pendingCount = countPendingScores(player)
        if pendingCount > 0 then
          pendingLabel:stoptweening()
          pendingLabel:diffusealpha(1)
          pendingLabel:settext(formatPendingText(pendingCount))
          pendingLabel:diffusecolor(pendingLabelColor(pendingCount))
        end
      end

      self.waiting[pn] = false
    end
    -- Download this player's result images (if any), but don't show anything yet --
    -- wait until every submitting player's response has come in (see tryShowResultDialogs)
    -- so the final single-vs-both layout is known before anything is shown, and no dialog
    -- ever has to visibly move after first appearing.
    if type(params.responseData) == "table" then
      local player = (pn == "P1") and PLAYER_1 or PLAYER_2
      resultPages(params.responseData, player, function(paths, imageError)
        if imageError and errLabel then errLabel:settext(imageError) end
        self.pendingResultImages[pn] = paths
        self.pendingResultResponses[pn] = nil
        tryShowResultDialogs(self)
      end)
    else
      self.pendingResultResponses[pn] = nil
      tryShowResultDialogs(self)
    end
  end,

  -- Handle pending scores at capacity
  ArrowCloudPendingFullMessageCommand = function(self, params)
    if not self.armed then return end
    if not params or not params.player then return end
    local pn = params.player
    local pendingLabel = self:GetChild(pn == "P1" and "ACPendingP1" or "ACPendingP2")
    if pendingLabel then
      pendingLabel:settext(formatPendingText(MAX_PENDING_SCORES))
      pendingLabel:diffusecolor(pendingLabelColor(MAX_PENDING_SCORES))
    end
  end,

  -- Route Back/Start/Select/MenuLeft/MenuRight to whichever player's result-image
  -- dialog is currently visible. There is no per-player input-redirection primitive
  -- in this engine, so redirection covers both players (same as EventOverlay/
  -- ACLoginModal elsewhere in this file) while either dialog is open; each event is
  -- still scoped to the correct dialog instance via event.PlayerNumber. Deliberately
  -- self-contained -- no dependency on any other theme file -- so this module keeps working
  -- if dropped into a different theme that has no equivalent of this one's pane-cycling/
  -- event-overlay input handling to coordinate with.
  DirectInputToACResultDialogCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if not top then return end

    -- Opportunistic theme-specific enhancement: if this exact theme's ScreenEvaluation
    -- common/default.lua is present (it isn't guaranteed to be -- this module needs to keep
    -- working without it), ask it to also stop its own pane-cycling/event-overlay input
    -- handling from reacting while we're up, so MenuLeft/MenuRight can't silently cycle the
    -- panes behind our dialog. Everything below (redirection + our own callback) works
    -- correctly with or without this.
    setResultDialogInput(top, true)

    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, true)
    end

    if self.resultDialogInputHandler then return end

    self.resultDialogInputHandler = function(event)
      if not (self.resultDialogVisible.P1 or self.resultDialogVisible.P2) then return false end

      -- Re-assert input redirection on every event while a dialog is open, not just when
      -- first showing it. set_input_redirected only gates this engine's own native "advance
      -- past this screen" handling for a given input event -- confirmed via engine source
      -- (ScreenManager::Input checks get_input_redirected before calling the native
      -- Screen::Input path, then always calls PassInputToLua regardless) -- it does NOT stop
      -- other registered Lua input callbacks (e.g. a host theme's own pane-cycling or event-
      -- overlay handlers) from also reacting to the same event and flipping redirection back
      -- off themselves. Screen::PassInputToLua *does* stop calling further callbacks once one
      -- returns true, but the iteration order is keyed by each Lua closure's raw memory
      -- address (std::map<const void*, LuaReference>), which is unpredictable and outside
      -- this module's control -- so this can't rely on running (or "winning") first. What it
      -- CAN rely on: every callback for a given event still runs synchronously within that
      -- same pass, so unconditionally restoring redirection here guarantees it's back on
      -- before the *next* event (e.g. this same button's release) is evaluated, regardless of
      -- what any other callback just did to it. (One residual, module-only limitation: this
      -- can't stop another callback's own side effects, like a pane silently cycling behind
      -- our fully-opaque dialog -- only that a dismiss press can no longer also fall through
      -- and exit the underlying screen.)
      for player in ivalues(PlayerNumber) do
        SCREENMAN:set_input_redirected(player, true)
      end

      if not event or not event.PlayerNumber then return false end
      if event.type ~= "InputEventType_FirstPress" then return false end

      local gbtn = event.GameButton

      -- Either player closes both dialogs at once, regardless of whose is visible.
      if gbtn == "Back" or gbtn == "Start" or gbtn == "Select" then
        for _, pn in ipairs({ "P1", "P2" }) do
          if self.resultDialogVisible[pn] then
            local dlg = self:GetChild(pn .. "ACDialog")
            if dlg then dlg:queuecommand("Hide") end
            self.resultDialogVisible[pn] = false
          end
        end
        local dim = self:GetChild("ResultDialogDim")
        if dim then dim:visible(false) end
        self:playcommand("DirectInputToEngineFromResultDialog")
        return true
      end

      -- Paging stays scoped to the pressing player's own dialog.
      local eventPn = ToEnumShortString(event.PlayerNumber)
      if not self.resultDialogVisible[eventPn] then return false end

      local dialog = self:GetChild(eventPn .. "ACDialog")
      if not dialog then return false end

      if gbtn == "MenuRight" then
        dialog:queuecommand("NextImage")
        return true
      elseif gbtn == "MenuLeft" then
        dialog:queuecommand("PrevImage")
        return true
      end

      return false
    end

    top:AddInputCallback(self.resultDialogInputHandler)
  end,

  DirectInputToEngineFromResultDialogCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if top and self.resultDialogInputHandler then
      top:RemoveInputCallback(self.resultDialogInputHandler)
    end
    self.resultDialogInputHandler = nil
    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, false)
    end

    -- Restore the opportunistic theme-specific enhancement's state too, if present (see
    -- DirectInputToACResultDialogCommand above).
    setResultDialogInput(top, false)
  end,

  -- Clean up dialog state when leaving the screen
  OffCommand = function(self)
    self.armed = false
    for _, pn in ipairs({ "P1", "P2" }) do
      local dialog = self:GetChild(pn .. "ACDialog")
      if dialog then
        dialog:playcommand("ResetDialogState")
      end
    end
    self:playcommand("DirectInputToEngineFromResultDialog")
    local dim = self:GetChild("ResultDialogDim")
    if dim then dim:visible(false) end
  end,

  LoadFont("Common Normal") .. {
    Name = "ACSubmitP1",
    InitCommand = function(self)
      self:xy(10, _screen.h - 48):zoom(0.6):halign(0)
      self:settext("")
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACSubmitP2",
    InitCommand = function(self)
      self:xy(_screen.w - 10, _screen.h - 48):zoom(0.6):halign(1)
      self:settext("")
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACErrorP1",
    InitCommand = function(self)
      self:xy(10, _screen.h - 64):zoom(0.5):halign(0)
      self:settext("")
      self:diffusecolor({ 1, 1, 1, 1 })
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACErrorP2",
    InitCommand = function(self)
      self:xy(_screen.w - 10, _screen.h - 64):zoom(0.5):halign(1)
      self:settext("")
      self:diffusecolor({ 1, 1, 1, 1 })
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACPendingP1",
    InitCommand = function(self)
      self:xy(10, _screen.h - 80):zoom(0.5):halign(0)
      self:settext("")
      self:diffusecolor({ 1, 0.8, 0.2, 1 }) -- Yellow/orange for pending
    end
  },
  LoadFont("Common Normal") .. {
    Name = "ACPendingP2",
    InitCommand = function(self)
      self:xy(_screen.w - 10, _screen.h - 80):zoom(0.5):halign(1)
      self:settext("")
      self:diffusecolor({ 1, 0.8, 0.2, 1 }) -- Yellow/orange for pending
    end
  },

  -- Single shared full-screen dim quad behind both per-player dialogs (see
  -- tryShowResultDialogs) -- avoids stacking two dim quads if both were ever
  -- visible at once.
  Def.Quad {
    Name = "ResultDialogDim",
    InitCommand = function(self)
      self:FullScreen():diffuse(0, 0, 0, 0.75):draworder(199):visible(false)
    end
  },

  -- per-player dialog overlays used after submission
  createACResultImageDialogActor("P1ACDialog", PLAYER_1),
  createACResultImageDialogActor("P2ACDialog", PLAYER_2)
}

moduleRegistration["ScreenSelectMusic"] = Def.ActorFrame {
  InitCommand = function(self)
    self.modalOpen = false
    self.sortMenuInjected = false
    self.inputHandler = nil
    self.sideStates = {}
    self.activeSides = {}
    self.pendingAuthChecks = 0
    self.pendingStarts = 0
    self.flowDone = false
    self.runToken = 0
    self.backoffs = { 3, 5, 8 }
    self.lastHandledInputAt = {}
    self.ignoreStartUntil = 0
  end,
  ModuleCommand = function(self)
    self:playcommand("InstallSortMenuHook")
    self:playcommand("DirectInputToEngine")
    self:queuecommand("RefreshVisuals")
    self:queuecommand("Tick")
  end,
  DirectInputToModalHandlerCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if not top then return end

    if self.inputHandler then
      top:RemoveInputCallback(self.inputHandler)
    end

    self.inputHandler = function(event)
      if not self.modalOpen then
        return false
      end

      if not event then return false end

      -- Some setups only surface release events here; treat any non-repeat as actionable.
      local gbtn = event.GameButton
      local rawButton = event.DeviceInput and event.DeviceInput.button or ""
      local eventType = tostring(event.type)
      if eventType ~= "InputEventType_Repeat" then
        -- continue
      else
        return false
      end

      local actionKey = tostring(gbtn ~= nil and gbtn or rawButton)
      local now = GetTimeSinceStart()

      if gbtn == "Start" and now < (self.ignoreStartUntil or 0) then
        return true
      end

      local lastHandled = self.lastHandledInputAt[actionKey]
      if lastHandled and (now - lastHandled) < 0.12 then
        return false
      end

      if gbtn == "Start" then
        self.lastHandledInputAt[actionKey] = now
        if self.flowDone then
          self:playcommand("Leave", { sound = "Start" })
          return true
        end

        -- Retry failed/unknown sides without touching already linked/success sides.
        local needsRetry = false
        for _, pn in ipairs(self.activeSides) do
          local state = self.sideStates[pn]
          if state and (state.status == "failure" or state.status == "unknown") then
            state.status = "checking"
            state.message = "Retrying key check..."
            state.showQr = false
            state.starting = false
            state.polling = false
            state.backoffIndex = 1
            needsRetry = true
          end
        end
        if needsRetry then
          self.flowDone = false
          local modal = self:GetChild("ACLoginModal")
          local startSound = modal and modal:GetChild("StartSound") or nil
          if startSound then startSound:play() end
          self:playcommand("RunAuthChecks")
          self:queuecommand("RefreshVisuals")
        else
          self:playcommand("Leave", { sound = "Start" })
        end
        return true
      end

      if (gbtn == "Back" or gbtn == "Select") or
        (rawButton == "DeviceButton_escape" or rawButton == "DeviceButton_backspace") then
        self.lastHandledInputAt[actionKey] = now
        self:playcommand("Leave", { sound = "Cancel" })
        return true
      end

      return false
    end

    top:AddInputCallback(self.inputHandler)
  end,
  CodeMessageCommand = function(self, params)
    if not self.modalOpen or not params or not params.Name then
      return
    end

    local name = tostring(params.Name):lower()
    if name:find("back", 1, true) or name:find("cancel", 1, true) or name:find("escape", 1, true) then
      self:playcommand("Leave", { sound = "Cancel" })
    end
  end,
  DirectInputToACLoginCommand = function(self)
    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, true)
    end
  end,
  DirectInputToEngineCommand = function(self)
    for player in ivalues(PlayerNumber) do
      SCREENMAN:set_input_redirected(player, false)
    end
  end,
  OffCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if top and self.inputHandler then
      top:RemoveInputCallback(self.inputHandler)
    end
    self.inputHandler = nil
    self.modalOpen = false
    self:playcommand("DirectInputToEngine")
    self.runToken = self.runToken + 1
  end,
  InstallSortMenuHookCommand = function(self)
    local top = SCREENMAN:GetTopScreen()
    if not top or top:GetName() ~= "ScreenSelectMusic" then return end

    local overlay = top:GetChild("Overlay")
    local sortmenu = overlay and overlay:GetChild("SortMenu") or nil
    if not sortmenu then
      self:sleep(0.15):queuecommand("InstallSortMenuHook")
      return
    end

    if sortmenu.custom_functions == nil then
      sortmenu.custom_functions = {}
    end

    if not sortmenu.custom_functions["Login / Re-link"] then
      sortmenu.custom_functions["Login / Re-link"] = function(event)
        if not hasAnyEligibleQrLoginPlayer() then return end
        local screen = SCREENMAN:GetTopScreen()
        if not screen or screen:GetName() ~= "ScreenSelectMusic" then return end
        local ov = screen:GetChild("Overlay")
        if ov then
          ov:queuecommand("DirectInputToEngine")
        end
        MESSAGEMAN:Broadcast("ACDeviceLoginOpen")
      end
    end

    if sortmenu.wheel_options then
      local existingIndex = nil
      local insertAfterIndex = nil

      for i = 1, #sortmenu.wheel_options do
        local option = sortmenu.wheel_options[i]
        if option and option[1] and option[1][1] == "ArrowCloud" and option[1][2] == "Login / Re-link" then
          existingIndex = i
          option[2] = hasAnyEligibleQrLoginPlayer
        elseif option and option[1] and option[1][1] == "ArrowCloud" and option[1][2] == "ACLeaderboard" then
          insertAfterIndex = i
        elseif insertAfterIndex == nil and option and option[1] and option[1][1] == "NextPlease" and option[1][2] == "SwitchProfile" then
          insertAfterIndex = i
        end
      end

      local loginOption = existingIndex and sortmenu.wheel_options[existingIndex]
        or { { "ArrowCloud", "Login / Re-link" }, hasAnyEligibleQrLoginPlayer }

      if existingIndex ~= nil then
        table.remove(sortmenu.wheel_options, existingIndex)
        if insertAfterIndex ~= nil and existingIndex < insertAfterIndex then
          insertAfterIndex = insertAfterIndex - 1
        end
      end

      if insertAfterIndex ~= nil then
        table.insert(sortmenu.wheel_options, insertAfterIndex + 1, loginOption)
      else
        table.insert(sortmenu.wheel_options, loginOption)
      end
    end
  end,
  ACDeviceLoginOpenMessageCommand = function(self)
    if not hasAnyEligibleQrLoginPlayer() then
      self.modalOpen = false
      return
    end

    self.runToken = self.runToken + 1
    self.modalOpen = true
    self.lastHandledInputAt = {}
    self.ignoreStartUntil = GetTimeSinceStart() + 0.35
    self.flowDone = false
    self.activeSides = {}
    self.sideStates = {}
    self.pendingAuthChecks = 0
    self.pendingStarts = 0

    for player in ivalues(GAMESTATE:GetHumanPlayers()) do
      if isEligibleQrLoginPlayer(player) then
        local pn = ToEnumShortString(player)
        self.activeSides[#self.activeSides + 1] = pn
        self.sideStates[pn] = {
          player = player,
          status = "checking",
          message = "Checking existing key...",
          showQr = false,
          starting = false,
          polling = false,
          backoffIndex = 1,
          nextPollAt = 0,
        }
      end
    end

    self:queuecommand("RefreshVisuals")
    self:queuecommand("FinalizeOpen")
  end,
  FinalizeOpenCommand = function(self)
    if not self.modalOpen then
      return
    end
    self:playcommand("DirectInputToACLogin")
    self:playcommand("DirectInputToModalHandler")
    self:playcommand("RunAuthChecks")
  end,
  LeaveCommand = function(self, params)
    self.runToken = self.runToken + 1
    self.modalOpen = false
    local soundName = params and params.sound or nil
    if soundName ~= nil then
      local modal = self:GetChild("ACLoginModal")
      local soundActor = modal and modal:GetChild(soundName == "Start" and "StartSound" or "CancelSound") or nil
      if soundActor then soundActor:play() end
    end
    self:playcommand("DirectInputToEngine")
    self:queuecommand("RefreshVisuals")
  end,
  RunAuthChecksCommand = function(self)
    local currentToken = self.runToken
    self.pendingAuthChecks = 0

    for _, pn in ipairs(self.activeSides) do
      local side = self.sideStates[pn]
      if side and side.status == "checking" then
        local config = readApiKey(side.player)
        local apiKey = config and config.apiKey or ""

        if apiKey == nil or apiKey == "" then
          side.status = "needs_login"
          side.message = "No key configured"
        else
          side.message = "Validating key..."
          self.pendingAuthChecks = self.pendingAuthChecks + 1
          requestAuthCheck(apiKey, function(response, ok)
            if self.runToken ~= currentToken then return end
            self.pendingAuthChecks = math.max(0, self.pendingAuthChecks - 1)

            if ok then
              side.status = "already_linked"
              side.message = "Already linked"
            else
              local code = response and response.statusCode or nil
              local err = response and response.error and ToEnumShortString(response.error) or nil
              if code == 401 or code == 403 then
                side.status = "needs_login"
                side.message = "Key invalid, login required"
              elseif err == "Blocked" then
                side.status = "unknown"
                side.message = "Host blocked by HttpAllowHosts"
              else
                -- Network/transient errors should not hard-fail; allow login flow.
                side.status = "needs_login"
                side.message = "Check unavailable, proceeding to login"
              end
            end

            if self.pendingAuthChecks == 0 then
              self:playcommand("StartNeededSessions")
            end
            self:queuecommand("RefreshVisuals")
          end)
        end
      end
    end

    if self.pendingAuthChecks == 0 then
      self:playcommand("StartNeededSessions")
      self:queuecommand("RefreshVisuals")
    end
  end,
  StartNeededSessionsCommand = function(self)
    local currentToken = self.runToken
    local hasNeedsLogin = false
    self.pendingStarts = 0

    for _, pn in ipairs(self.activeSides) do
      local side = self.sideStates[pn]
      if side and side.status == "needs_login" then
        hasNeedsLogin = true
        side.status = "starting"
        side.message = "Starting login session..."
        side.starting = true
        self.pendingStarts = self.pendingStarts + 1

        requestDeviceLoginStart({
          machineLabel = getMachineLabel(),
          clientVersion = "ITGMania",
          themeVersion = THEME and THEME:GetThemeDisplayName() or "theme"
        }, function(response, ok, body)
          if self.runToken ~= currentToken then return end
          self.pendingStarts = math.max(0, self.pendingStarts - 1)
          side.starting = false

          if ok and body and body.sessionId and body.pollToken and body.verificationUrl then
            side.sessionId = tostring(body.sessionId)
            side.pollToken = tostring(body.pollToken)
            side.verificationUrl = tostring(body.verificationUrl)
            side.shortCode = body.shortCode and tostring(body.shortCode) or ""
            side.pollIntervalSeconds = tonumber(body.pollIntervalSeconds) or 3
            side.expiresAt = tonumber(body.expiresAt)
            side.nextPollAt = GetTimeSinceStart() + 0.5
            side.backoffIndex = 1
            side.status = "waiting"
            side.message = "Waiting for approval"
            side.showQr = true
          else
            local err = response and response.error and ToEnumShortString(response.error) or nil
            local code = response and response.statusCode or nil
            side.status = "failure"
            side.showQr = false
            if err == "Blocked" then
              side.message = "Host blocked by HttpAllowHosts"
            else
              side.message = "Unable to start login"
            end
          end

          if self.pendingStarts == 0 then
            self:playcommand("AssessCompletion")
          end
          self:queuecommand("RefreshVisuals")
        end)
      end
    end

    if not hasNeedsLogin then
      self:playcommand("AssessCompletion")
    end
  end,
  TickCommand = function(self)
    if self.runToken == nil then return end
    if not self.modalOpen then
      self:sleep(0.2):queuecommand("Tick")
      return
    end
    local now = GetTimeSinceStart()
    local currentToken = self.runToken

    for _, pn in ipairs(self.activeSides) do
      local side = self.sideStates[pn]
      if side and side.status == "waiting" and side.sessionId and side.pollToken then
        if side.expiresAt and now > side.expiresAt then
          side.status = "failure"
          side.message = "Session expired"
          side.showQr = false
          self:queuecommand("RefreshVisuals")
        elseif not side.polling and now >= (side.nextPollAt or 0) then
          side.polling = true
          requestDeviceLoginPoll(side.sessionId, side.pollToken, function(response, ok, body)
            if self.runToken ~= currentToken then return end
            side.polling = false
            if side.status ~= "waiting" then return end

            if not ok or not body then
              local idx = math.min(side.backoffIndex or 1, #self.backoffs)
              side.nextPollAt = GetTimeSinceStart() + self.backoffs[idx]
              side.backoffIndex = math.min(idx + 1, #self.backoffs)
              side.message = "Network issue, retrying..."
              self:queuecommand("RefreshVisuals")
              return
            end

            local pollStatus = body.status and tostring(body.status) or "pending"
            if pollStatus == "pending" then
              side.nextPollAt = GetTimeSinceStart() + (tonumber(side.pollIntervalSeconds) or 3)
              side.backoffIndex = 1
              side.message = "Waiting for approval"
            elseif pollStatus == "consumed" then
              if body.apiKey and tostring(body.apiKey) ~= "" then
                local okWrite, reason = writeApiKey(side.player, tostring(body.apiKey))
                if okWrite then
                  side.status = "success"
                  side.message = "Linked successfully"
                  side.showQr = false
                  -- Refresh the in-memory SL table (writeApiKey only touches disk) so the
                  -- Select Music scorebox/leaderboard picks up the new key immediately,
                  -- instead of waiting for the next profile load.
                  if type(ParseArrowCloudIni) == "function" then
                    ParseArrowCloudIni(side.player)
                  end
                  MESSAGEMAN:Broadcast("ChartParsed")
                else
                  side.status = "failure"
                  side.message = "Write failed: " .. tostring(reason or "unknown")
                end
              else
                side.status = "failure"
                side.message = "Already completed elsewhere"
              end
            elseif pollStatus == "cancelled" then
              side.status = "failure"
              side.message = "Login cancelled"
            elseif pollStatus == "expired" then
              side.status = "failure"
              side.message = "Session expired"
            else
              side.nextPollAt = GetTimeSinceStart() + (tonumber(side.pollIntervalSeconds) or 3)
            end

            self:playcommand("AssessCompletion")
            self:queuecommand("RefreshVisuals")
          end)
        end
      end
    end

    self:sleep(0.2):queuecommand("Tick")
  end,
  AssessCompletionCommand = function(self)
    local hasPending = false
    for _, pn in ipairs(self.activeSides) do
      local side = self.sideStates[pn]
      if side and (side.status == "checking" or side.status == "needs_login" or side.status == "starting" or side.status == "waiting") then
        hasPending = true
        break
      end
    end
    self.flowDone = not hasPending
  end,
  RefreshVisualsCommand = function(self)
    local modal = self:GetChild("ACLoginModal")
    if modal then
      modal:visible(self.modalOpen)
    end

    local panelP1 = modal and modal:GetChild("PanelP1") or nil
    local panelP2 = modal and modal:GetChild("PanelP2") or nil
    local hasP1 = self.sideStates["P1"] ~= nil
    local hasP2 = self.sideStates["P2"] ~= nil

    if panelP1 then
      panelP1:visible(hasP1)
      panelP1:x(hasP2 and (_screen.cx - 160) or _screen.cx)
    end
    if panelP2 then
      panelP2:visible(hasP2)
      panelP2:x(_screen.cx + 160)
    end

    for _, pn in ipairs({ "P1", "P2" }) do
      local side = self.sideStates[pn]
      local panel = (pn == "P1") and panelP1 or panelP2
      local status = panel and panel:GetChild("Status") or nil
      local code = panel and panel:GetChild("Code") or nil
      local url = panel and panel:GetChild("Url") or nil

      if side then
        if status then
          if side.status == "already_linked" then
            status:zoom(0.58):diffuse(0.2, 1, 0.2, 1):settext(pn .. ": ✔ Already Logged In")
          else
            status:zoom(0.54):diffuse(1, 1, 1, 1):settext((pn .. ": ") .. tostring(side.message or ""))
          end
        end
        if code then code:settext(side.shortCode and ("Code: " .. side.shortCode) or "") end
        if url then
          url:settext("")
        end
        if panel then
          if side.showQr and side.verificationUrl and side.status == "waiting" then
            panel:playcommand("SetQr", { url = side.verificationUrl })
          else
            panel:playcommand("ClearQr")
          end
        end
      else
        if status then status:zoom(0.54):diffuse(1, 1, 1, 1):settext("") end
        if code then code:settext("") end
        if url then url:settext("") end
        if panel then panel:playcommand("ClearQr") end
      end
    end

    local footer = modal and modal:GetChild("Footer") or nil
    if footer then
      footer:visible(true)
    end
  end,

  Def.ActorFrame {
    Name = "ACLoginModal",
    InitCommand = function(self) self:visible(false) end,
    LoadActor(THEME:GetPathS("Common", "start")) .. {
      Name = "StartSound",
      IsAction = true,
      SupportPan = false,
    },
    LoadActor(THEME:GetPathS("Common", "Cancel")) .. {
      Name = "CancelSound",
      IsAction = true,
      SupportPan = false,
    },
    Def.Quad {
      InitCommand = function(self)
        self:FullScreen():diffuse(Color.Black):diffusealpha(0.88)
      end
    },
    Def.Quad {
      InitCommand = function(self)
        self:xy(_screen.cx, 28):zoomto(620, 2):diffuse(1, 1, 1, 0.03)
      end
    },
    LoadFont("Common Bold") .. {
      InitCommand = function(self)
        self:xy(_screen.cx, 28):zoom(0.56):settext("ARROW CLOUD LOGIN")
      end
    },

    Def.ActorFrame {
      Name = "PanelP1",
      InitCommand = function(self) self:xy(_screen.cx - 160, _screen.cy - 4) end,
      SetQrCommand = function(self, params)
        local url = params and params.url or ""
        if self._lastQrUrl == url then return end
        self._lastQrUrl = url

        local verts, pixelSize = buildQrVertices(url, 124)
        local outer = self:GetChild("QROuter")
        local border = self:GetChild("QRBorder")
        local inset = self:GetChild("QRInset")
        local data = self:GetChild("QRCodeData")
        if not verts or not data then
          if outer then outer:visible(false) end
          if border then border:visible(false) end
          if inset then inset:visible(false) end
          if data then data:visible(false) end
          return
        end

        if outer then outer:visible(true) end
        if border then border:visible(true) end
        if inset then inset:visible(true) end
        data:visible(true)
        data:SetVertices(verts)
        data:zoom(pixelSize)
      end,
      ClearQrCommand = function(self)
        self._lastQrUrl = nil
        local outer = self:GetChild("QROuter")
        local border = self:GetChild("QRBorder")
        local inset = self:GetChild("QRInset")
        local data = self:GetChild("QRCodeData")
        if outer then outer:visible(false) end
        if border then border:visible(false) end
        if inset then inset:visible(false) end
        if data then data:visible(false) end
      end,
      Def.Quad {
        InitCommand = function(self) self:zoomto(270, 248):diffuse(1, 1, 1, 0.12) end
      },
      Def.Quad {
        InitCommand = function(self) self:zoomto(266, 244):diffuse(0.09, 0.09, 0.1, 0.98) end
      },
      Def.Quad {
        InitCommand = function(self) self:y(-105):zoomto(270, 34):diffuse(0.14, 0.14, 0.16, 1) end
      },
      Def.Quad {
        Name = "QROuter",
        InitCommand = function(self)
          self:zoom(144):xy(0, -10):diffuse(Color.Black):visible(false)
        end
      },
      Def.Quad {
        Name = "QRInset",
        InitCommand = function(self)
          self:zoom(136):xy(0, -10):diffuse(Color.Black):visible(false)
        end
      },
      Def.Quad {
        Name = "QRBorder",
        InitCommand = function(self)
          self:zoom(140):xy(0, -10):diffuse(Color.White):visible(false)
        end
      },
      Def.ActorMultiVertex {
        Name = "QRCodeData",
        InitCommand = function(self)
          self:SetDrawState({ Mode = "DrawMode_Quads" })
          self:xy(-62, -72):visible(false)
        end
      },
      LoadFont("Common Bold") .. {
        InitCommand = function(self) self:y(-105):zoom(0.54):settext("PLAYER 1") end
      },
      LoadFont("Common Normal") .. {
        Name = "Status",
        InitCommand = function(self) self:xy(0, 78):zoom(0.56):maxwidth(430):settext("") end
      },
      LoadFont("Common Normal") .. {
        Name = "Code",
        InitCommand = function(self) self:xy(0, 108):zoom(0.58):diffuse(0.95, 0.95, 0.95, 1):settext("") end
      },
      LoadFont("Common Normal") .. {
        Name = "Url",
        InitCommand = function(self) self:xy(0, 122):zoom(0.35):maxwidth(620):settext("") end
      }
    },

    Def.ActorFrame {
      Name = "PanelP2",
      InitCommand = function(self) self:xy(_screen.cx + 160, _screen.cy - 4) end,
      SetQrCommand = function(self, params)
        local url = params and params.url or ""
        if self._lastQrUrl == url then return end
        self._lastQrUrl = url

        local verts, pixelSize = buildQrVertices(url, 124)
        local outer = self:GetChild("QROuter")
        local border = self:GetChild("QRBorder")
        local inset = self:GetChild("QRInset")
        local data = self:GetChild("QRCodeData")
        if not verts or not data then
          if outer then outer:visible(false) end
          if border then border:visible(false) end
          if inset then inset:visible(false) end
          if data then data:visible(false) end
          return
        end

        if outer then outer:visible(true) end
        if border then border:visible(true) end
        if inset then inset:visible(true) end
        data:visible(true)
        data:SetVertices(verts)
        data:zoom(pixelSize)
      end,
      ClearQrCommand = function(self)
        self._lastQrUrl = nil
        local outer = self:GetChild("QROuter")
        local border = self:GetChild("QRBorder")
        local inset = self:GetChild("QRInset")
        local data = self:GetChild("QRCodeData")
        if outer then outer:visible(false) end
        if border then border:visible(false) end
        if inset then inset:visible(false) end
        if data then data:visible(false) end
      end,
      Def.Quad {
        InitCommand = function(self) self:zoomto(270, 248):diffuse(1, 1, 1, 0.12) end
      },
      Def.Quad {
        InitCommand = function(self) self:zoomto(266, 244):diffuse(0.09, 0.09, 0.1, 0.98) end
      },
      Def.Quad {
        InitCommand = function(self) self:y(-105):zoomto(270, 34):diffuse(0.14, 0.14, 0.16, 1) end
      },
      Def.Quad {
        Name = "QROuter",
        InitCommand = function(self)
          self:zoom(144):xy(0, -10):diffuse(Color.Black):visible(false)
        end
      },
      Def.Quad {
        Name = "QRInset",
        InitCommand = function(self)
          self:zoom(136):xy(0, -10):diffuse(Color.Black):visible(false)
        end
      },
      Def.Quad {
        Name = "QRBorder",
        InitCommand = function(self)
          self:zoom(140):xy(0, -10):diffuse(Color.White):visible(false)
        end
      },
      Def.ActorMultiVertex {
        Name = "QRCodeData",
        InitCommand = function(self)
          self:SetDrawState({ Mode = "DrawMode_Quads" })
          self:xy(-62, -72):visible(false)
        end
      },
      LoadFont("Common Bold") .. {
        InitCommand = function(self) self:y(-105):zoom(0.54):settext("PLAYER 2") end
      },
      LoadFont("Common Normal") .. {
        Name = "Status",
        InitCommand = function(self) self:xy(0, 78):zoom(0.56):maxwidth(430):settext("") end
      },
      LoadFont("Common Normal") .. {
        Name = "Code",
        InitCommand = function(self) self:xy(0, 108):zoom(0.58):diffuse(0.95, 0.95, 0.95, 1):settext("") end
      },
      LoadFont("Common Normal") .. {
        Name = "Url",
        InitCommand = function(self) self:xy(0, 122):zoom(0.35):maxwidth(620):settext("") end
      }
    },

    Def.ActorFrame {
      Name = "Footer",
      InitCommand = function(self)
        self:xy(_screen.cx, _screen.h - 42)
      end,
      LoadFont("Common Bold") .. {
        InitCommand = function(self)
          self:zoom(0.56):settext("PRESS SELECT/BACK TO CLOSE")
        end
      }
    }
  }
}

-- ---------------------------------------------------------------------------------------------
-- Title screen connection status for Arrow Cloud
-- Simple check: hit /auth-check with the first available ArrowCloud API key. No partial states.
-- Renders a compact label in the top-right: "✔ Arrow Cloud" or "❌ Arrow Cloud".

moduleRegistration["ScreenTitleMenu"] = Def.ActorFrame {
  InitCommand = function(self)
    -- position near top-right
    self:xy(_screen.w - 10, 15):zoom(0.8):halign(1)
  end,
  ModuleCommand = function(self)
    self:queuecommand("CheckConnection")
  end,

  -- Perform the auth check.
  CheckConnectionCommand = function(self)
    local bmt = self:GetChild("Status")
    local errMsg = self:GetChild("ErrorMessage")
    if not bmt then return end

    -- start with a neutral label while checking
    bmt:settext("Arrow Cloud: checking…")

    -- Hit the hello-world endpoint (root) without auth headers.
    local url = BASE_URL .. "/"
    NETWORK:HttpRequest {
      url = url,
      method = "GET",
      connectTimeout = 6,
      transferTimeout = 6,
      onResponse = function(response)
        -- Treat HTTP 200 as success; anything else (including errors) as failure.
        local ok = false
        if type(response) == "table" and response.statusCode == 200 then
          ok = true
        end
        -- Log details safely (truncate body, avoid secrets)
        local status = response and response.statusCode or "(nil)"
        local err = response and response.error and ToEnumShortString(response.error) or nil
        local body = response and response.body or ""
        if type(body) ~= "string" then body = tostring(body) end
        if #body > 256 then body = body:sub(1, 256) .. "…" end
        debugPrint("Hello-check: status=" .. tostring(status) .. (err and (" error=" .. err) or "") .. " body=" .. body)

        if ok then
          bmt:settext("✔ Arrow Cloud")
        else
          bmt:settext("❌ Arrow Cloud")
          if err == "Blocked" then
            errMsg:settext("Host not configured in Preferences.ini\nAdd \"*.arrowcloud.dance\" to HttpAllowHosts")
          end
        end
      end
    }
  end,

  -- The text node we update
  LoadFont("Common Normal") .. {
    Name = "Status",
    InitCommand = function(self)
      self:halign(1)
      self:settext("Arrow Cloud")
    end
  },

  LoadFont("Common Normal") .. {
    Name = "ErrorMessage",
    InitCommand = function(self)
      self:xy(0, 24):halign(1)
      self:zoom(0.6)
      self:settext("")
    end
  }
}

return moduleRegistration, {
  ReadProfile=readApiKey, EligibleLogin=hasAnyEligibleQrLoginPlayer,
  RetryActor=createRetryActor, EventPages=eventPages
}
