--- Exposes currently implemented core declarations and standalone composition roots.

--- @class SyncFacade
--- @field Class SyncClass Class bootstrap.
--- @field Budget SyncBudget Bounded resource accounting class.
--- @field Limits SyncLimits Immutable capacity profile class.
--- @field Schema SyncSchema Explicit schema declaration class.
--- @field Server SyncServer Local server composition root.
--- @field Client SyncClient Local client composition root.
--- @field types SyncWireTypes Immutable wire-type factories.
local statesync = {
    Class = require("statesync.core.Class"),
    Budget = require("statesync.core.Budget"),
    Limits = require("statesync.core.Limits"),
    Schema = require("statesync.schema.Schema"),
    Server = require("statesync.Server"),
    Client = require("statesync.Client"),
    types = require("statesync.codec.WireTypes"),
}

return statesync
