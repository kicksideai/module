-- Log entry rows. One row per acknowledged write.
local sql = require("sql")
local registry = require("registry")
local uuid = require("uuid")
local contract = require("contract")

-- The target_db requirement writes the host database resource ID here.
local DB_CONFIG = "acme.starter.persist:db_config"

type DeliveryResult = {
    id: string?,
    label: string?,
    created: boolean?,
    conflict: boolean?,
}

local repo = {}

local function notify_changed(): error?
    local definition, definition_err = contract.get("kickside.contract:realtime")
    if definition_err then return definition_err end
    if not definition then
        return errors.new({
            kind = errors.UNAVAILABLE,
            retryable = true,
            message = "realtime contract is unavailable",
        })
    end
    local realtime, open_err = definition:open()
    if open_err then return open_err end
    if not realtime then
        return errors.new({
            kind = errors.UNAVAILABLE,
            retryable = true,
            message = "realtime binding is unavailable",
        })
    end
    local result, broadcast_err = realtime:broadcast({ topic = "acme.starter.changed", data = {} })
    if broadcast_err then return broadcast_err end
    if type(result) ~= "table" or result.success ~= true then
        local reason = type(result) == "table" and tostring(result.error or "no result") or "no result"
        return errors.new({
            kind = errors.INTERNAL,
            retryable = false,
            message = "starter notification refused: " .. reason,
        })
    end
    return nil
end

function repo.db_id(): (string?, error?)
    local entry, err = registry.get(DB_CONFIG)
    if err then return nil, err end
    local meta = entry and entry.meta
    local db_id = type(meta) == "table" and meta.db_id or nil
    if type(db_id) ~= "string" or db_id == "" then
        return nil, errors.new({
            message = DB_CONFIG .. " has no db_id; bind the target_db requirement",
            kind = errors.INVALID,
            retryable = false,
        })
    end
    return db_id, nil
end

local function with_db<T>(fn: (db: sql.DB) -> (T?, error?)): (T?, error?)
    local db_id, id_err = repo.db_id()
    if not db_id then return nil, id_err end
    local db, err = sql.get(db_id)
    if err then return nil, err end
    if not db then
        return nil, errors.new({
            kind = errors.UNAVAILABLE,
            retryable = true,
            message = "database handle is unavailable",
        })
    end
    local result, rerr = fn(db)
    db:release()
    return result, rerr
end

-- Insert one log entry. Returns the generated row id.
function repo.insert(label: string, content: string): (string?, error?)
    local id, err = with_db(function(db: sql.DB): (string?, error?)
        local generated_id = uuid.v7()
        local _, insert_err = db:execute(
            "INSERT INTO acme_starter_log_entries (id, label, content) VALUES ($1, $2, $3)",
            { generated_id, label, content })
        if insert_err then return nil, insert_err end
        return generated_id, nil
    end)
    if err then return nil, err end
    local notify_err = notify_changed()
    if notify_err then return nil, notify_err end
    return id, nil
end

function repo.deliver(label: string, content: string, origin: string, sink_op: string, key: string): (DeliveryResult?, error?)
    local delivery, err = with_db(function(db: sql.DB): (DeliveryResult?, error?)
        local rows, insert_err = db:query([[
            INSERT INTO acme_starter_log_entries (id, label, content, origin, sink_op, idempotency_key)
            VALUES ($1, $2, $3, $4, $5, $6)
            ON CONFLICT (origin, sink_op, idempotency_key) DO NOTHING
            RETURNING id, label
        ]], { uuid.v7(), label, content, origin, sink_op, key })
        if insert_err then return nil, insert_err end
        if rows and rows[1] then
            return {
                id = tostring(rows[1].id),
                label = tostring(rows[1].label),
                created = true,
            }, nil
        end
        local stored, read_err = db:query([[
            SELECT id, label, content FROM acme_starter_log_entries
            WHERE origin = $1 AND sink_op = $2 AND idempotency_key = $3
        ]], { origin, sink_op, key })
        if read_err then return nil, read_err end
        local row = stored and stored[1]
        if not row then
            return nil, errors.new({
                kind = errors.INTERNAL,
                retryable = false,
                message = "durable delivery is missing",
            })
        end
        if row.label ~= label or row.content ~= content then
            return { conflict = true }, nil
        end
        return {
            id = tostring(row.id),
            label = tostring(row.label),
            created = false,
        }, nil
    end)
    if err then return nil, err end
    if delivery and not delivery.conflict then
        local notify_err = notify_changed()
        if notify_err then return nil, notify_err end
    end
    return delivery, nil
end

-- Number of log entries written so far.
function repo.count(): (number?, error?)
    return with_db(function(db: sql.DB): (number?, error?)
        local rows, err = db:query("SELECT COUNT(*) AS n FROM acme_starter_log_entries", {})
        if err then return nil, err end
        local row = rows and rows[1]
        return tonumber(row and (row.n or row["COUNT(*)"])) or 0, nil
    end)
end

return repo
