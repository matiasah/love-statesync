--- Qualifies immutable bounded structured batches, ordered generations and caller-reference ownership.

local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Records = require("spec.support.LogRecords")

--- Builds fresh input whose array and record lifetimes can be observed independently.
--- @return SyncLogRecordBatch batch Immutable record owner.
--- @return table weak Weak record/array witnesses.
local function witnessed()
    local record = Records.make()
    local input = { record }
    return Batch:new(input), setmetatable({ record, input }, { __mode = "v" })
end

--- Checks ownership while a batch lives, then returns only weak observations from its expired frame.
--- @return table weak Weak witnesses with no remaining fixture-owned batch reference.
local function inspected()
    local batch, weak = witnessed()
    collectgarbage("collect")
    collectgarbage("collect")
    assert.is_nil(weak[2])
    assert.is_not_nil(weak[1])
    assert.equals(weak[1], batch:getRecord(1))
    return weak
end

--- Registers focused structured-batch capture and rejection cases.
--- @return nil
describe("LogRecordBatch", function()
    --- Input-array edits must not change immutable record order, even when sequence gaps are valid.
    --- @return nil
    it("copies ordered references and protects all published metadata and indexes", function()
        local first = Records.make({ active = false, number = 0 }, {}, nil, { sequence = 0 })
        local last = Records.make({}, {}, nil, { sequence = 5 })
        local input = { first, last }
        local batch = Batch:new(input)
        input[1], input[2] = last, nil
        assert.equals(first, batch:getRecord(1))
        assert.equals(last, batch:getRecord(2))
        assert.is_false(batch:getRecord(1):toTable().fields.active)
        assert.equals(0, batch:getRecord(1):toTable().fields.number)
        assert.equals("s1", batch.streamId)
        assert.equals(0, batch.firstSequence)
        assert.equals(5, batch.lastSequence)
        assert.equals(first:getScalarBytes() + last:getScalarBytes(), batch:getBytes())
        --- Ordinary writes may not replace an immutable header.
        --- @return nil
        assert.has_error(function() batch.streamId = "changed" end, "log_record_batch_is_immutable")
        --- Private array lookup is also protected, not merely hidden by convention.
        --- @return nil
        assert.has_error(function() batch._records[1] = last end, "log_record_batch_is_immutable")
    end)

    --- Dense bounded construction must not accept inferred holes, metatables or noncanonical payloads.
    --- @return nil
    it("rejects malformed empty sparse and nonrecord arrays", function()
        local record = Records.make()
        for _, input in ipairs({
            false, {}, { {} }, { record, false }, { [1] = record, [3] = record },
            { [0] = record }, { ["1"] = record }, { [0.5] = record }, setmetatable({ record }, {}),
        }) do assert.is_false(pcall(Batch.new, Batch, input)) end
        local batch = Batch:new({ record })
        for _, index in ipairs({ 0, 2, 0.5, 0 / 0, "1" }) do
            assert.is_false(pcall(Batch.getRecord, batch, index))
        end
    end)

    --- A batch is one immutable generation with strict order rather than a reorderable record bag.
    --- @return nil
    it("rejects mixed streams duplicate and regressing sequences", function()
        local first = Records.make({}, {}, nil, { sequence = 1 })
        for _, last in ipairs({
            Records.make({}, {}, nil, { sequence = 1 }),
            Records.make({}, {}, nil, { sequence = 0 }),
            Records.make({}, {}, nil, { streamId = "other", sequence = 2 }),
        }) do assert.is_false(pcall(Batch.new, Batch, { first, last })) end
    end)

    --- The maximum count must actually retain64 inputs and reject the next one.
    --- @return nil
    it("captures 64 actual records and rejects a sixty-fifth", function()
        local input = {}
        for sequence = 0, 63 do input[#input + 1] = Records.make({}, {}, nil, { sequence = sequence }) end
        local batch = Batch:new(input)
        assert.equals(64, batch:getCount())
        assert.equals(63, batch:getRecord(64).sequence)
        input[65] = Records.make({}, {}, nil, { sequence = 64 })
        assert.is_false(pcall(Batch.new, Batch, input))
        assert.equals(64, batch:getCount())
    end)

    --- Logical aggregate admission differs from per-record admission and encoded output size.
    --- @return nil
    it("captures exactly 65536 logical bytes and rejects aggregate overflow", function()
        local values, input = {}, {}
        for index = 1, 8 do values["f" .. index] = string.rep("\0", index == 8 and 861 or 1024) end
        for sequence = 0, 7 do input[#input + 1] = Records.make(values, { zone = 0 }, nil, { sequence = sequence }) end
        local batch = Batch:new(input)
        assert.equals(65536, batch:getBytes())
        assert.equals(8192, batch:getMaximumRecordBytes())
        input[9] = Records.make({}, {}, nil, { sequence = 8 })
        assert.is_false(pcall(Batch.new, Batch, input))
    end)

    --- Captured references must retain their immutable values but never their caller-owned source array.
    --- @return nil
    it("owns records independently without a global lifetime registry", function()
        local weak = inspected()
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(weak[1])
    end)
end)
