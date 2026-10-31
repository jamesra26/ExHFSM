local U = {}

function U.copy(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for k, v in pairs(value) do result[k] = U.copy(v) end
    return result
end

function U.integer(value, lo, hi)
    return type(value) == 'number' and value == value and value >= lo and value <= hi and value % 1 == 0
end

function U.array(value)
    if type(value) ~= 'table' or getmetatable(value) then return false end
    local count = 0
    for key in pairs(value) do
        if not U.integer(key, 1, #value) then return false end
        count = count + 1
    end
    return count == #value
end

function U.id(value)
    return type(value) == 'string' and #value >= 1 and #value <= 64 and value:match('^[A-Za-z0-9_-]+$') ~= nil
end

function U.string(value, max)
    return type(value) == 'string' and #value > 0 and #value <= max
end

-- Validate before encoding: rejects cycles, metatables, non-finite numbers and
-- non-JSON keys. The encoder is injected so production measures actual bytes.
function U.data(value, limit, depthLimit, encode)
    if type(value) ~= 'table' then return nil, 'invalid_argument' end
    local seen, entries = {}, 0
    local function visit(v, depth)
        local kind = type(v)
        if kind == 'number' then return v == v and v ~= math.huge and v ~= -math.huge end
        if kind == 'string' then return #v <= limit end
        if kind == 'boolean' then return true end
        if kind ~= 'table' or getmetatable(v) or seen[v] or depth > depthLimit then return false end
        seen[v] = true
        for k, child in pairs(v) do
            entries = entries + 1
            if entries > limit or not (type(k) == 'string' or U.integer(k, 1, limit)) then return false end
            if type(k) == 'string' and #k > limit then return false end
            if not visit(child, depth + 1) then return false end
        end
        seen[v] = nil
        return true
    end
    if not visit(value, 1) then return nil, 'invalid_argument' end
    local ok, encoded = pcall(encode, value)
    if not ok or type(encoded) ~= 'string' then return nil, 'invalid_argument' end
    if #encoded > limit then return nil, 'limit_exceeded' end
    return U.copy(value)
end

-- Single resume: no suspended callback is ever resumed by this library.
function U.invoke(fn, ctx)
    local co = coroutine.create(function() return fn(ctx) end)
    local ok, result = coroutine.resume(co)
    if coroutine.status(co) ~= 'dead' then
        if coroutine.close then pcall(coroutine.close, co) end
        return false, 'callback yielded'
    end
    return ok, result
end

return U
