-- Function Block implementation. Receives exactly { input, config } and runs
-- the same persistence path the sink and HTTP API use.
local repo = require("repo")

type ExecuteResult = {
    entry_id: string,
    label: string,
    count: number,
}

local function execute(args: unknown): (ExecuteResult?, error?)
    local payload = type(args) == "table" and (args :: { [string]: unknown }) or {}
    local input = type(payload.input) == "table" and (payload.input :: { [string]: unknown }) or {}
    local config = type(payload.config) == "table" and (payload.config :: { [string]: unknown }) or {}

    local content = input.content
    if type(content) ~= "string" or content == "" then
        return nil, errors.new({
            kind = errors.INVALID,
            retryable = false,
            message = "content is required",
        })
    end

    local label = "block"
    if type(input.label) == "string" and input.label ~= "" then
        label = input.label
    elseif type(config.default_label) == "string" and config.default_label ~= "" then
        label = config.default_label
    end

    local id, err = repo.insert(label, content)
    if err then return nil, err end
    if not id then
        return nil, errors.new({
            kind = errors.INTERNAL,
            retryable = false,
            message = "log insert returned no entry id",
        })
    end

    local count, count_err = repo.count()
    if count_err then return nil, count_err end
    return { entry_id = id, label = label, count = count or 0 }, nil
end

return { execute = execute }
