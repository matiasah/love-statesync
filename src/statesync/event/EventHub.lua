--- Dispatches bounded typed event occurrences with isolated listeners.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local EventListener = require("statesync.event.EventListener")

--- @class SyncEventHubOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field maximumListeners integer? Maximum listener registrations.
--- @field maximumQueued integer? Maximum pending occurrences.

--- @class SyncEventHub
--- @field private _reservation SyncReservation? Owned hub accounting.
--- @field private _listeners table<string, table<integer, table>> Listener arrays.
--- @field private _queue table<integer, table> Bounded occurrence queue.
--- @field private _maximumListeners integer Listener capacity.
--- @field private _maximumQueued integer Queue capacity.
--- @field private _closed boolean Whether the hub is fenced.
--- @field private _subscriptions table<string, table<string, boolean>> Subscriber authorization.
--- @field private _gaps table<string, integer> Sequenced gap counters.
--- @diagnostic disable-next-line: assign-type-mismatch
local EventHub = Class.define("SyncEventHub")

--- Constructs a bounded local typed-event hub.
--- @param _self SyncEventHub Unused receiver.
--- @param options SyncEventHubOptions Capacity and budget.
--- @return SyncEventHub hub Open hub.
function EventHub.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_event_hub_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumListeners" or key == "maximumQueued",
            "invalid_event_hub_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_event_hub_budget")
    local listenerMaximum = options.maximumListeners or 64
    local queueMaximum = options.maximumQueued or 256
    assert(listenerMaximum >= 1 and listenerMaximum <= 1024 and listenerMaximum % 1 == 0,
        "invalid_event_listener_capacity")
    assert(queueMaximum >= 1 and queueMaximum <= Limits.bootstrap():get("localEventQueue")
        and queueMaximum % 1 == 0, "invalid_event_queue_capacity")
    local owner = setmetatable({
        _listeners = {},
        _queue = {},
        _maximumListeners = listenerMaximum,
        _maximumQueued = queueMaximum,
        _closed = false,
        _subscriptions = {},
        _gaps = {},
    }, EventHub)
    local admitted = Budget.reserve(options.budget, { items = listenerMaximum + queueMaximum })
    assert(admitted.ok, "event_hub_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Subscribes one listener to an exact event declaration or name.
--- @param eventType table Event declaration or semantic name.
--- @param listener SyncEventListener Listener instance.
--- @return SyncResult result Subscription result.
function EventHub:subscribe(eventType, listener)
    if self._closed then return Result.failure("event_hub_closed") end
    local called, validated = pcall(EventListener.validate, listener)
    if not called then return Result.failure("invalid_event_listener") end
    local name
    if type(eventType) == "table" and eventType.getName then
        name = eventType:getName()
    elseif type(eventType) == "string" then
        name = eventType
    else
        return Result.failure("invalid_event_type")
    end
    if type(name) ~= "string" then return Result.failure("invalid_event_type") end
    local listeners = self._listeners[name]
    if not listeners then listeners = {}; self._listeners[name] = listeners end
    if #listeners >= self._maximumListeners then return Result.failure("event_listener_capacity") end
    for index = 1, #listeners do
        if listeners[index] == validated then return Result.failure("duplicate_event_listener") end
    end
    listeners[#listeners + 1] = validated
    self._subscriptions[name] = self._subscriptions[name] or {}
    self._subscriptions[name][tostring(validated)] = true
    return Result.success(validated)
end

--- Queues one immutable typed occurrence.
--- @param eventType table Event declaration or semantic name.
--- @param values table<string, any> Plain occurrence values.
--- @return SyncResult result Queue admission result.
function EventHub:publish(eventType, values)
    if self._closed then return Result.failure("event_hub_closed") end
    local name
    if type(eventType) == "table" and eventType.getName then
        name = eventType:getName()
    elseif type(eventType) == "string" then
        name = eventType
    else
        return Result.failure("invalid_event_type")
    end
    if type(values) ~= "table" or getmetatable(values) ~= nil then
        return Result.failure("invalid_event_values")
    end
    if #self._queue >= self._maximumQueued then return Result.failure("event_queue_full") end
    local occurrence = { name = name, values = {}, subscriberName = nil }
    for key, value in next, values do
        if type(key) ~= "string" then return Result.failure("invalid_event_values") end
        occurrence.values[key] = value
    end
    self._queue[#self._queue + 1] = occurrence
    return Result.success(occurrence)
end

--- Dispatches queued occurrences and isolates listener exceptions.
--- @param maximum integer Maximum dispatches.
--- @return integer dispatched Number of delivered occurrences.
--- @return string? reason Stable work or capacity reason.
function EventHub:update(maximum)
    if self._closed then return 0, "event_hub_closed" end
    if type(maximum) ~= "number" or maximum < 1 or maximum > 256 or maximum % 1 ~= 0 then
        return 0, "invalid_event_work"
    end
    local dispatched = 0
    while dispatched < maximum and #self._queue > 0 do
        local occurrence = table.remove(self._queue, 1)
        local listeners = self._listeners[occurrence.name] or {}
        for index = 1, #listeners do
            pcall(listeners[index].onEvent, listeners[index], occurrence)
        end
        dispatched = dispatched + 1
    end
    return dispatched
end

--- Authorizes or rejects a subscriber identity for an event name.
--- @param eventName string Event name.
--- @param subscriber string Subscriber identity.
--- @param authorized boolean Authorization decision.
--- @return boolean recorded Whether authorization was recorded.
--- @return string? reason Stable validation reason.
function EventHub:setAuthorized(eventName, subscriber, authorized)
    if self._closed then return false, "event_hub_closed" end
    if type(eventName) ~= "string" or type(subscriber) ~= "string"
        or type(authorized) ~= "boolean" then
        return false, "invalid_event_authorization"
    end
    self._subscriptions[eventName] = self._subscriptions[eventName] or {}
    self._subscriptions[eventName][subscriber] = authorized
    return true
end

--- Records one detected sequenced delivery gap.
--- @param eventName string Event name.
--- @return integer gaps Bounded gap count.
function EventHub:recordGap(eventName)
    if type(eventName) ~= "string" then return 0 end
    self._gaps[eventName] = math.min(
        Limits.bootstrap():get("localEventQueue"),
        (self._gaps[eventName] or 0) + 1)
    return self._gaps[eventName]
end

--- Fences the hub and retires accounting.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function EventHub:dispose()
    if self._closed then
        if self._reservation then return false, "event_hub_in_use" end
        return true
    end
    self._closed = true
    self._listeners = {}
    self._queue = {}
    if self._reservation then
        local released = self._reservation:release()
        if not released.ok then return false, "event_hub_disposal_failed" end
        self._reservation = nil
    end
    return true
end

return EventHub
