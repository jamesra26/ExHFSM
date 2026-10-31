local U = require 'shared.core.util'
local Registry = require 'shared.core.registry'
local config = require 'config.shared'
local T = { count = 0 }
function T.encode(value)
    local kind = type(value)
    if kind == 'string' then return string.format('%q', value) end
    if kind ~= 'table' then return tostring(value) end
    local items = {}
    for k, v in pairs(value) do items[#items + 1] = T.encode(k) .. ':' .. T.encode(v) end
    table.sort(items)
    return '{' .. table.concat(items, ',') .. '}'
end
function T.registry(overrides)
    local cfg, serial, wall = U.copy(config), 0, 0
    for k, v in pairs(overrides or {}) do cfg[k] = v end
    local r = Registry.new(cfg, { side = 'server', encode = T.encode, invoke = U.invoke,
        callable = function(fn) return type(fn) == 'function' end,
        token = function() serial = serial + 1; return 'token-' .. serial end,
        now = function() return wall end })
    return r, function(ms) wall = ms end
end
function T.definition(a, b, transitions)
    return { id = 'Root', kind = 'machine', initial = 'A', states = {
        a or { id = 'A', kind = 'state' }, b or { id = 'B', kind = 'state' },
    }, transitions = transitions or { { id = 'go', kind = 'trigger', event = 'go', from = 'A', to = 'B' } } }
end
function T.create(r, d, options)
    local handle, err = r:call('owner', 'CreateMachine', d or T.definition(), options or { driver = 'manual' })
    assert(handle, err)
    return handle
end
function T.call(r, name, h, ...)
    local result, err = r:call('owner', name, h, ...)
    assert(result, name .. ': ' .. tostring(err))
    return result
end
function T.eq(actual, expected)
    assert(T.encode(actual) == T.encode(expected), 'expected ' .. T.encode(expected) .. ', got ' .. T.encode(actual))
end
function T.path(r, h, expected) T.eq(T.call(r, 'GetSnapshot', h).activePath, expected) end
function T.error(r, name, h, code, ...)
    local value, err = r:call('owner', name, h, ...)
    assert(not value, 'unexpected success: ' .. name)
    T.eq(err, code)
end
function T.test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then error('FAIL ' .. name .. '\n' .. err) end
    T.count = T.count + 1
    print('PASS ' .. name)
end
return T
