--- A minimal read-only protobuf reader (store-library plan § 3.3, phase 5): Ubisoft Connect's `configurations` cache and
--- Battle.net's `product.db`. Varints and length-delimited fields (fixed32 / fixed64 read as raw bytes); no schema, no
--- groups. Pure: bytes in, fields out. A malformed buffer fails closed: nil and the first failing step ("field <n> at <pos>").
--- Varints are Lua numbers (exact up to 2^53, which store ids stay under).

local M = {}

local WIRE_VARINT, WIRE_FIXED64, WIRE_LEN, WIRE_FIXED32 = 0, 1, 2, 5

--- A varint at `pos` (1-based): value, next position; or nil.
function M.varint(buf, pos)
  local result, mult = 0, 1
  for i = 0, 9 do
    local b = buf:byte(pos + i)
    if not b then return nil end
    result = result + (b % 128) * mult
    if b < 128 then return result, pos + i + 1 end
    mult = mult * 128
  end
  return nil
end

--- Every field of one message: { { num, wire, value } } in order (value: number for a varint, a byte string otherwise),
--- or nil and the failing step.
function M.fields(buf)
  buf = tostring(buf or "")
  local out, pos, n = {}, 1, #buf
  while pos <= n do
    local key, p = M.varint(buf, pos)
    if not key then return nil, "key at " .. pos end
    local num, wire = math.floor(key / 8), key % 8
    if num == 0 then return nil, "field 0 at " .. pos end
    local value
    if wire == WIRE_VARINT then
      value, p = M.varint(buf, p)
      if not value then return nil, "field " .. num .. " at " .. pos end
    elseif wire == WIRE_LEN then
      local len
      len, p = M.varint(buf, p)
      if not len or p + len - 1 > n then return nil, "field " .. num .. " at " .. pos end
      value = buf:sub(p, p + len - 1)
      p = p + len
    elseif wire == WIRE_FIXED64 or wire == WIRE_FIXED32 then
      local len = wire == WIRE_FIXED64 and 8 or 4
      if p + len - 1 > n then return nil, "field " .. num .. " at " .. pos end
      value = buf:sub(p, p + len - 1)
      p = p + len
    else
      return nil, "field " .. num .. " wire " .. wire .. " at " .. pos
    end
    out[#out + 1] = { num = num, wire = wire, value = value }
    pos = p
  end
  return out
end

--- The first value of field `num`, or nil.
function M.get(fields, num)
  for _, f in ipairs(fields or {}) do if f.num == num then return f.value end end
  return nil
end

--- Every value of field `num` (a repeated field), in order.
function M.all(fields, num)
  local out = {}
  for _, f in ipairs(fields or {}) do if f.num == num then out[#out + 1] = f.value end end
  return out
end

--- Test helpers (pure): encode a varint / a field, so tests build their own bytes.
function M._varint(v)
  local out = {}
  repeat
    local b = v % 128
    v = math.floor(v / 128)
    out[#out + 1] = string.char(v > 0 and b + 128 or b)
  until v == 0
  return table.concat(out)
end
function M._field(num, value)
  if type(value) == "number" then return M._varint(num * 8 + WIRE_VARINT) .. M._varint(value) end
  return M._varint(num * 8 + WIRE_LEN) .. M._varint(#value) .. value
end

return M
