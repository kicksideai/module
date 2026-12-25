-- Lifecycle test for the starter log sink: the port is published, the write
-- persists a row and acknowledges per the kickside.data:writable ABI.
local test = require("test")
local funcs = require("funcs")
local registry = require("registry")
local security = require("security")
local repo = require("repo")
local channel = require("channel")
local time = require("time")
local uuid = require("uuid")
local process = require("process")
local http = require("http")
local get_status = require("get_status")

local WRITE_ID = "acme.starter.sink:write"
local SINK_ID = "acme.starter:log_sink"
local PORT_ID = "acme.starter:log"
local BLOCK_FN_ID = "acme.starter.blocks:block_write_log"

-- Delivery keys are durable across runs on a persistent database, so each run
-- writes under its own key space.
local RUN_ID = uuid.v7()

local function delivery_key(name: string): string
    return RUN_ID .. ":" .. name
end

local function executor(actor_id)
    return funcs.new():with_actor(security.new_actor(actor_id, {}))
end

local function count_rows(): number
    local count, err = repo.count()
    test.is_nil(err)
    assert(type(count) == "number", "row count must be a number")
    return count
end

local function define_tests()
    test.describe("acme.starter log sink", function()
        test.it("notifies the mounted page after sink and Block writes commit", function()
            local mailbox = process.listen("starter.notification")
            local _, register_err = process.registry.register("starter.notifications")
            test.is_nil(register_err)
            local before = count_rows()
            local policy, policy_err = security.policy("app:writer")
            test.is_nil(policy_err)
            local writer_scope = security.new_scope({ policy })
            local writer = executor("starter-test-user"):with_scope(writer_scope)
            local written, write_err = writer:call(WRITE_ID, {
                origin = "starter-test-sync", idempotency_key = delivery_key("notification"),
                input = { content = "notification from sink" },
            })
            local sink_message = channel.select({ mailbox:case_receive(), time.after("2s"):case_receive() })
            local blocked, block_err = writer:call(BLOCK_FN_ID, {
                input = { content = "notification from Block" },
            })
            local block_message = channel.select({ mailbox:case_receive(), time.after("2s"):case_receive() })
            process.registry.unregister("starter.notifications")
            process.unlisten(mailbox)

            test.is_nil(write_err)
            test.is_true(written.success, tostring(written.error and written.error.message))
            test.is_nil(block_err)
            test.not_nil(blocked.entry_id)
            test.eq(sink_message.channel, mailbox, "sink write must notify through the realtime contract")
            test.eq(block_message.channel, mailbox, "Block write must notify through the realtime contract")
            test.eq(sink_message.value.topic, "acme.starter.changed")
            test.eq(block_message.value.topic, "acme.starter.changed")
            test.eq(sink_message.value.count, before + 1, "notification follows the committed insert")
            test.eq(block_message.value.count, before + 2, "notification follows the committed insert")
            test.eq(next(sink_message.value.data), nil, "notification contains no stored content")
        end)

        test.it("publishes the log port bound to the writable sink", function()
            local entry, err = registry.get(PORT_ID)
            test.is_nil(err)
            test.not_nil(entry, PORT_ID .. " is missing")

            local sink, sink_err = registry.get(SINK_ID)
            test.is_nil(sink_err)
            test.not_nil(sink, SINK_ID .. " is missing")
        end)

        test.it("stores rows in the database bound by target_db", function()
            local db_id, err = repo.db_id()
            test.is_nil(err)
            test.eq(db_id, "app:db")
            local migration = registry.get("acme.starter.migrations:01_create_log_entries")
            test.eq(migration.meta.target_db, db_id)
        end)

        test.it("acknowledges a write and stamps the configured label", function()
            local res, err = executor("starter-test-user"):call(WRITE_ID, {
                origin = "starter-test-sync",
                sink_op = "upsert",
                idempotency_key = delivery_key("starter-t-1"),
                config = { label = "TEST" },
                input = { content = "hello from the lifecycle test" },
            })
            test.is_nil(err)
            test.not_nil(res)
            test.is_true(res.success, "write did not acknowledge")
            test.eq(res.result, "created")
            test.eq(res.dest_ref.label, "TEST")
            test.not_nil(res.dest_ref.id, "created result must carry the row id")
        end)

        test.it("persists one row per acknowledged write", function()
            local before = count_rows()

            local res, err = executor("starter-test-user"):call(WRITE_ID, {
                origin = "starter-test-sync",
                sink_op = "upsert",
                idempotency_key = delivery_key("starter-t-2"),
                input = { content = "row persisted by the suite" },
            })
            test.is_nil(err)
            test.is_true(res.success, "write did not acknowledge")

            local after = count_rows()
            test.eq(after, before + 1, "write must insert exactly one row")
        end)

        test.it("rejects a write without content", function()
            local res, err = executor("starter-test-user"):call(WRITE_ID, {
                origin = "starter-test-sync",
                sink_op = "upsert",
                input = {},
            })
            test.is_nil(err)
            test.eq(res.success, false)
            test.is_nil(res.result, "failure envelope must not carry result")
            test.not_nil(res.error)
            test.eq(res.error.scope, "item")
            test.eq(res.error.retriable, false)
        end)

        test.it("refuses absent origins and delivery keys before persisting", function()
            local before = count_rows()
            for _, origin in ipairs({ false, "", "   " }) do
                local res, err = executor("starter-test-user"):call(WRITE_ID, {
                    origin = origin, sink_op = "upsert", idempotency_key = "anonymous",
                    input = { content = "anonymous" },
                })
                test.is_nil(err)
                test.eq(res.success, false)
                test.eq(res.error.code, "invalid_request")
                test.eq(res.error.retriable, false)
            end
            local res, err = executor("starter-test-user"):call(WRITE_ID, {
                origin = "starter-test-sync", sink_op = "upsert", input = { content = "unkeyed" },
            })
            test.is_nil(err)
            test.eq(res.success, false)
            test.eq(res.error.code, "invalid_request")
            local after = count_rows()
            test.eq(after, before)
        end)

        test.it("replays one durable effect with its original destination", function()
            local before = count_rows()
            local request = { origin = "starter-replay-sync", sink_op = "upsert", idempotency_key = delivery_key("retry"),
                config = { label = "REPLAY" }, input = { content = "one effect" } }
            local first, first_err = executor("starter-test-user"):call(WRITE_ID, request)
            test.is_nil(first_err)
            test.is_true(first.success)
            local replay, replay_err = executor("starter-test-user"):call(WRITE_ID, request)
            test.is_nil(replay_err)
            test.is_true(replay.success)
            test.eq(replay.result, first.result)
            test.eq(replay.dest_ref.id, first.dest_ref.id)
            test.eq(replay.dest_ref.label, first.dest_ref.label)
            local after = count_rows()
            test.eq(after, before + 1)
        end)

        test.it("refuses a changed content or label under a durable delivery key", function()
            local request = { origin = "starter-bound-sync", sink_op = "upsert", idempotency_key = delivery_key("bound"),
                config = { label = "ORIGINAL" }, input = { content = "original" } }
            local first, first_err = executor("starter-test-user"):call(WRITE_ID, request)
            test.is_nil(first_err)
            test.is_true(first.success)
            local before = count_rows()
            for _, changed in ipairs({
                { config = { label = "ORIGINAL" }, input = { content = "changed" } },
                { config = { label = "CHANGED" }, input = { content = "original" } },
            }) do
                changed.origin = request.origin
                changed.sink_op = request.sink_op
                changed.idempotency_key = request.idempotency_key
                local res, err = executor("starter-test-user"):call(WRITE_ID, changed)
                test.is_nil(err)
                test.eq(res.success, false)
                test.eq(res.error.code, "conflict")
                test.eq(res.error.retriable, false)
            end
            local after = count_rows()
            test.eq(after, before)
        end)

        test.it("keeps the same key independent across writing origins", function()
            local before = count_rows()
            local ids = {}
            for _, origin in ipairs({ "starter-origin-one", "starter-origin-two" }) do
                local res, err = executor("starter-test-user"):call(WRITE_ID, {
                    origin = origin, sink_op = "upsert", idempotency_key = delivery_key("shared"),
                    input = { content = "same key" },
                })
                test.is_nil(err)
                test.is_true(res.success)
                ids[#ids + 1] = res.dest_ref.id
            end
            test.is_true(ids[1] ~= ids[2])
            local after = count_rows()
            test.eq(after, before + 2)
        end)

        test.it("deduplicates concurrent retries in durable storage", function()
            local before = count_rows()
            local pending = {}
            for i = 1, 2 do
                local cmd, err = executor("starter-test-user"):async(WRITE_ID, {
                    origin = "starter-concurrent-sync", sink_op = "upsert", idempotency_key = delivery_key("race"),
                    input = { content = "concurrent" },
                })
                test.is_nil(err)
                pending[#pending + 1] = cmd
            end
            local ids = {}
            for _, cmd in ipairs(pending) do
                local selected = channel.select({ cmd:response():case_receive(), time.after("60s"):case_receive() })
                test.not_nil(selected.value, "concurrent delivery does not answer")
                local payload, err = cmd:result()
                test.is_nil(err)
                local result = payload:data()
                test.is_true(result.success)
                ids[#ids + 1] = result.dest_ref.id
            end
            test.eq(ids[1], ids[2])
            local after = count_rows()
            test.eq(after, before + 1)
        end)

        test.it("applies one concurrent payload and refuses the divergent retry", function()
            local before = count_rows()
            local pending = {}
            for _, content in ipairs({ "first payload", "second payload" }) do
                local cmd, err = executor("starter-test-user"):async(WRITE_ID, {
                    origin = "starter-divergent-sync", sink_op = "upsert", idempotency_key = delivery_key("divergent-race"),
                    input = { content = content },
                })
                test.is_nil(err)
                pending[#pending + 1] = cmd
            end
            local applied, refused = 0, 0
            for _, cmd in ipairs(pending) do
                local selected = channel.select({ cmd:response():case_receive(), time.after("60s"):case_receive() })
                test.not_nil(selected.value, "concurrent delivery does not answer")
                local payload, err = cmd:result()
                test.is_nil(err)
                local result = payload:data()
                if result.success then
                    applied = applied + 1
                else
                    test.eq(result.error.code, "conflict")
                    test.eq(result.error.retriable, false)
                    refused = refused + 1
                end
            end
            test.eq(applied, 1)
            test.eq(refused, 1)
            local after = count_rows()
            test.eq(after, before + 1)
        end)

        test.it("executes the write-log Block and returns its persisted result", function()
            local before = count_rows()

            local res, err = executor("starter-test-user"):call(BLOCK_FN_ID, {
                input = { content = "hello from the Block" },
                config = { default_label = "BLOCK" },
            })
            test.is_nil(err)
            test.not_nil(res)
            test.not_nil(res.entry_id)
            test.eq(res.label, "BLOCK")
            test.eq(res.count, before + 1)

            local after = count_rows()
            test.eq(after, before + 1)
        end)

        test.it("returns a structured INVALID error when Block content is missing", function()
            local res, err = executor("starter-test-user"):call(BLOCK_FN_ID, {
                input = {},
            })
            test.is_nil(res)
            test.not_nil(err)
            test.is_true(errors.is(err, errors.INVALID), "missing content must return errors.INVALID")
        end)

        test.it("redacts internal storage errors on GET /starter/status HTTP 500 responses", function()
            local captured_status = 0
            local captured_body: { [string]: unknown } = {}
            local logged_errors = 0
            local fake_http = {
                CONTENT = http.CONTENT,
                STATUS = http.STATUS,
                request = function() return {} end,
                response = function()
                    return {
                        set_content_type = function() end,
                        set_status = function(_, status: integer) captured_status = status end,
                        write_json = function(_, body: { [string]: unknown }) captured_body = body end,
                    }
                end,
            }
            local handler = get_status.new({
                http = fake_http,
                security = { actor = function() return { id = "starter-test-user" } end },
                repo = {
                    count = function()
                        return nil, errors.new({
                            kind = errors.INTERNAL,
                            retryable = false,
                            message = "pq: relation acme_starter_log_entries does not exist",
                        })
                    end,
                },
                log = {
                    error = function() logged_errors = logged_errors + 1 end,
                },
            }).handler

            local _, call_err = handler()
            test.is_nil(call_err)
            test.eq(captured_status, 500)
            test.eq(captured_body.success, false)
            test.eq(captured_body.error, "status unavailable")
            test.is_nil((string.find(tostring(captured_body.error), "pq:", 1, true)))
            test.eq(logged_errors, 1)
        end)

        test.it("returns a structured INTERNAL error when status handler lacks HTTP context", function()
            local res, err = executor("starter-test-user"):call("acme.starter.api:get_status")
            test.is_nil(res)
            test.not_nil(err)
            test.is_true(errors.is(err, errors.INTERNAL), "missing http context must return errors.INTERNAL")
        end)
    end)
end

local run_cases = test.run_cases(define_tests)
return { run = function(options) return run_cases(options) end }
