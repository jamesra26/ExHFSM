local Registry = require 'shared.core.registry'
local Scheduler = require 'shared.core.scheduler'
local U = require 'shared.core.util'
local config = require 'config.shared'
-- Preserve the documented nil,error pair across Cfx return serialization.
-- The default without_hole mode encodes { [2] = error } as a map, whose Lua
-- length can be zero in the caller. This setting is local to ExHFSM's VM.
msgpack.set_array('with_hole')
local now = Scheduler.clock(GetGameTimer)
local side = IsDuplicityVersion() and 'server' or 'client'
local epoch = ('%s:%s:%x:%x'):format(side, GetCurrentResourceName(), GetGameTimer(), math.random(0, 0x7fffffff))
local serial = 0
local function token()
    serial = serial + 1
    return ('%s:%x:%x'):format(epoch, serial, math.random(0, 0x7fffffff))
end
local function callable(fn)
    return type(fn) == 'function' or type(fn) == 'table'
        and type(rawget(fn, '__cfx_functionReference')) == 'string'
end
local function invoke(fn, ctx)
    if type(fn) == 'function' then return U.invoke(fn, ctx) end
    -- Calling the proxy directly awaits __cfx_async_retval. Read the raw result
    -- instead: never register an async continuation capable of resuming the core.
    -- This detects a remote Wait but cannot cancel work in the owner's VM.
    local ok, values = pcall(function()
        return msgpack.unpack(Citizen.InvokeFunctionReference(rawget(fn, '__cfx_functionReference'), msgpack.pack_args(ctx)))
    end)
    if not ok then return false, tostring(values) end
    if type(values) ~= 'table' then return false, 'remote callback failed' end
    if type(values[1]) == 'table' and rawget(values[1], '__cfx_async_retval') then
        return false, 'remote callback yielded; owner continuation is outside ExHFSM control'
    end
    return true, values[1]
end
local registry = Registry.new(config, { side = side, now = now, token = token,
    encode = json.encode, callable = callable, invoke = invoke })
local scheduler = Scheduler.new(registry, now, config.schedulerBudgetMs)
local names = { 'CreateMachine', 'DestroyMachine', 'Start', 'Stop', 'Tick', 'Trigger',
    'RequestStateChange', 'StateCanExit', 'SetContext', 'SetTickInterval', 'GetSnapshot', 'GetGraph', 'ListMachines' }
for _, name in ipairs(names) do
    exports(name, function(...)
        local owner = GetInvokingResource()
        return registry:call(owner, name, ...)
    end)
end

-- Resource-private bridge, not an export or cross-resource global contract.
ExHFSMRuntime = { registry = registry, scheduler = scheduler, now = now,
    config = config, token = token, stopped = false }
