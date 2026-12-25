-- kickside.data:writable sink that persists each written item and logs it to
-- the runtime console.
local logger = require("logger")
local repo = require("repo")

local log = logger:named("starter.log")

type SinkError = {
    code: string,
    message: string,
    retriable: boolean,
    scope: string,
}

type SinkResult = {
    success: boolean,
    result: string?,
    dest_ref: { id: string?, label: string? }?,
    error: SinkError?,
}

local function fail(code: string, message: string, retriable: boolean, scope: string?): SinkResult
    return {
        success = false,
        error = {
            code = code,
            message = message,
            retriable = retriable == true,
            scope = scope or "item",
        },
    }
end

local function write(raw_req: unknown): SinkResult
    local req = type(raw_req) == "table" and (raw_req :: { [string]: unknown }) or {}
    local config = type(req.config) == "table" and (req.config :: { [string]: unknown }) or {}
    local input = type(req.input) == "table" and (req.input :: { [string]: unknown }) or {}

    local origin = type(req.origin) == "string" and req.origin or ""
    if origin:match("^%s*$") then return fail("invalid_request", "origin is required", false) end
    local key = type(req.idempotency_key) == "string" and req.idempotency_key or ""
    if key:match("^%s*$") then return fail("invalid_request", "idempotency_key is required", false) end

    local sink_op = type(req.sink_op) == "string" and req.sink_op or "upsert"
    if sink_op ~= "upsert" then return fail("invalid_request", "unsupported sink operation: " .. sink_op, false) end

    local content = input.content
    if content == nil or content == "" then return fail("invalid_request", "write requires input.content", false) end

    local label = type(config.label) == "string" and config.label ~= "" and config.label or "LOG"

    local delivery, err = repo.deliver(label, tostring(content), origin, sink_op, key)
    if err then
        log:error("log write storage failure", { error = tostring(err) })
        return fail("provider_unavailable", "storage unavailable", true, "flow")
    end
    if not delivery then
        return fail("provider_unavailable", "storage unavailable", true, "flow")
    end

    if delivery.conflict then return fail("conflict", "delivery key is bound to different content or label", false) end
    if delivery.created then
        log:info("log write", { label = label, id = delivery.id })
    end
    return { success = true, result = "created", dest_ref = { id = delivery.id, label = delivery.label } }
end

return { write = write }
