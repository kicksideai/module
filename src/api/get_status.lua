-- GET /starter/status — module identity plus the number of persisted log
-- entries. Authn is enforced by the router (token_auth + endpoint_firewall);
-- the actor check keeps direct invocations honest.
local http = require("http")
local security = require("security")
local logger = require("logger")
local http_errors = require("http_errors")
local repo = require("repo")

local log = logger:named("acme.starter.api.get_status")

type StatusResponse = {
    set_content_type: (self: StatusResponse, content_type: string) -> (),
    set_status: (self: StatusResponse, status: integer) -> (),
    write_json: (self: StatusResponse, body: { [string]: unknown }) -> (),
}

type StatusHttp = {
    CONTENT: { JSON: string },
    STATUS: { OK: integer, UNAUTHORIZED: integer },
    response: () -> StatusResponse?,
    request: () -> unknown?,
}

type StatusSecurity = {
    actor: () -> unknown?,
}

type StatusRepo = {
    count: () -> (number?, error?),
}

type StatusLogger = {
    error: (self: StatusLogger, message: string, fields: { [string]: unknown }?) -> (),
}

type StatusDeps = {
    http: StatusHttp?,
    security: StatusSecurity?,
    repo: StatusRepo?,
    log: StatusLogger?,
}

local function new(dependencies: StatusDeps?): { handler: () -> (nil, error?) }
    local deps = dependencies or {}
    local http_mod = deps.http or http
    local security_mod = deps.security or security
    local repo_mod = deps.repo or repo
    local log_mod = deps.log or log

    local function handler(): (nil, error?)
        local res = http_mod.response()
        local req = http_mod.request()
        if not res or not req then
            return nil, errors.new({
                kind = errors.INTERNAL,
                retryable = false,
                message = "no http context",
            })
        end
        res:set_content_type(http_mod.CONTENT.JSON)

        local actor = security_mod.actor()
        if not actor then
            res:set_status(http_mod.STATUS.UNAUTHORIZED)
            res:write_json({ success = false, error = "authentication required" })
            return nil, nil
        end

        local count, err = repo_mod.count()
        if err then
            local status = http_errors.classify(err)
            if status >= 500 then
                log_mod:error("failed to count log entries", { error = tostring(err) })
                res:set_status(status)
                res:write_json({ success = false, error = "status unavailable" })
                return nil, nil
            end
            res:set_status(status)
            res:write_json(http_errors.response(err))
            return nil, nil
        end

        res:set_status(http_mod.STATUS.OK)
        res:write_json({ success = true, module = "acme/starter", count = count })
        return nil, nil
    end

    return { handler = handler }
end

local default = new()
return { handler = default.handler, new = new }
