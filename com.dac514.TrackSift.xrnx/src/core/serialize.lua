--[[
  Lua-literal serialisation for TrackSift's own state files (manifest, index).
  Pure Lua. Output is deterministic (sorted keys); loading runs in an empty
  environment, so a state file can never call functions.
]]

local M = {}

local function is_array(t)
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  for i = 1, n do
    if t[i] == nil then
      return false
    end
  end
  return true
end

local function key_order(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then
    return ta < tb
  end
  return a < b
end

---@param v any
---@param indent string
---@param out string[]
local function emit(v, indent, out)
  local tv = type(v)
  if tv == "string" then
    out[#out + 1] = string.format("%q", v)
  elseif tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then
      error("serialize: cannot store " .. tostring(v), 0)
    end
    out[#out + 1] = (math.floor(v) == v and math.abs(v) < 2 ^ 53) and string.format("%d", v)
      or string.format("%.17g", v)
  elseif tv == "boolean" then
    out[#out + 1] = tostring(v)
  elseif tv == "table" then
    local inner = indent .. "  "
    out[#out + 1] = "{\n"
    if is_array(v) then
      for _, item in ipairs(v) do
        out[#out + 1] = inner
        emit(item, inner, out)
        out[#out + 1] = ",\n"
      end
    else
      local keys = {}
      for k in pairs(v) do
        local tk = type(k)
        if tk ~= "string" and tk ~= "number" then
          error("serialize: unsupported key type " .. tk, 0)
        end
        keys[#keys + 1] = k
      end
      table.sort(keys, key_order)
      for _, k in ipairs(keys) do
        out[#out + 1] = inner
        if type(k) == "string" and k:match "^[%a_][%w_]*$" then
          out[#out + 1] = k
        else
          out[#out + 1] = "["
          emit(k, inner, out)
          out[#out + 1] = "]"
        end
        out[#out + 1] = " = "
        emit(v[k], inner, out)
        out[#out + 1] = ",\n"
      end
    end
    out[#out + 1] = indent .. "}"
  else
    error("serialize: unsupported value type " .. tv, 0)
  end
end

---@param v any strings, numbers, booleans and tables of those
---@return string Lua source: "return <literal>\n"
function M.encode(v)
  local out = { "return " }
  emit(v, "", out)
  out[#out + 1] = "\n"
  return table.concat(out)
end

---@param source string
---@return any value, string? error
function M.decode(source)
  if source:byte(1) == 27 then
    return nil, "refusing binary chunk"
  end
  local fn, err = loadstring(source, "=state")
  if not fn then
    return nil, err
  end
  setfenv(fn, {})
  local ok, value = pcall(fn)
  if not ok then
    return nil, tostring(value)
  end
  return value
end

return M
