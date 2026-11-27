-- Shared energy of a dome: the primary generator plus its supporting generators.
-- Also keeps the dome's combat statistics.
local config = require("scripts.config")

local M = {}

function M.stats(sh)
  local s = sh.stats
  if not s then
    s = { kills = 0, dealt = 0, absorbed = 0 }
    sh.stats = s
  end
  return s
end

function M.members(sh)
  local list = { sh.entity }
  for _, id in pairs(sh.supports) do
    local support = storage.shields[id]
    if support and support.entity.valid then
      list[#list + 1] = support.entity
    end
  end
  return list
end

function M.count(sh)
  return #M.members(sh)
end

function M.energy(sh)
  local total = 0
  for _, e in pairs(M.members(sh)) do
    total = total + e.energy
  end
  return total
end

-- Full buffer of one generator (quality raises it). The entity's own buffer size is
-- kept just above its charge every tick to meter grid input (see tick_inputs), so it
-- is not the capacity.
function M.capacity(entity)
  return config.base_buffer * (1 + entity.quality.level * config.quality_buffer_bonus)
end

function M.buffer(sh)
  local total = 0
  for _, e in pairs(M.members(sh)) do
    total = total + M.capacity(e)
  end
  return total
end

-- Leaves room in a generator's buffer for exactly one tick of its allowed grid input.
local function meter(e)
  local sh = storage.shields[e.unit_number]
  if not sh then return end
  local capacity = sh.capacity
  if not capacity then
    capacity = M.capacity(e)
    sh.capacity = capacity
  end
  e.electric_buffer_size = math.min(capacity, e.energy + (sh.flow or 0))
end

-- Takes `amount` from all members in proportion to what each holds.
-- Returns false (and empties the pool) if there was not enough.
function M.drain(sh, amount)
  if amount <= 0 then return true end
  local members = M.members(sh)
  local total = 0
  for _, e in pairs(members) do
    total = total + e.energy
  end
  if amount > total then
    for _, e in pairs(members) do
      e.energy = 0
      meter(e)
    end
    sh.drained = (sh.drained or 0) + total
    return false
  end
  local keep = 1 - amount / total
  for _, e in pairs(members) do
    e.energy = e.energy * keep
    -- Re-meter at once: the grid must not refill the hole within this tick.
    meter(e)
  end
  sh.drained = (sh.drained or 0) + amount
  return true
end

function M.empty(sh)
  for _, e in pairs(M.members(sh)) do
    e.energy = 0
    meter(e)
  end
end

-- Max grid input of one generator, J per tick (quality raises it).
function M.max_input(entity)
  return config.input_flow * (1 + entity.quality.level * config.quality_input_bonus) / 60
end

-- Smooth grid draw. The dome spends energy in lumps (upkeep every update, hits, field
-- pulses); left alone, the buffer would refill each lump at full input power and the
-- grid would see a spike train. Instead every member's grid input follows the dome's
-- average spending plus a slow refill of its own deficit, and changes only gradually.
-- A runtime write to input_flow_limit is ignored by the electric network, so the rate
-- is enforced by tick_inputs through the buffer size.
-- Called once per update for every dome (primary or idle generator).
function M.smooth_input(sh)
  local per_tick = (sh.drained or 0) / config.update_interval
  sh.drained = 0
  local avg = sh.avg_draw or per_tick
  avg = avg + (per_tick - avg) * config.draw_smoothing
  sh.avg_draw = avg

  local members = M.members(sh)
  local total_capacity = 0
  for _, e in pairs(members) do
    total_capacity = total_capacity + M.capacity(e)
  end
  if total_capacity <= 0 then return end
  local refill_ticks = config.refill_seconds * 60
  for _, e in pairs(members) do
    local record = storage.shields[e.unit_number]
    if record then
      local max_in = M.max_input(e)
      local capacity = M.capacity(e)
      local share = avg * capacity / total_capacity
      -- Aim a little below full: a full buffer stops taking input for the rest of the
      -- update, which would show as a dip every update.
      local aim = capacity - share * config.update_interval * 2
      local target = share + (aim - e.energy) / refill_ticks
      target = math.max(0, math.min(max_in, target))
      local current = record.flow or 0
      local step = max_in * config.input_ramp
      current = current + math.max(-step, math.min(step, target - current))
      record.flow = math.max(0, math.min(max_in, current))
    end
  end
end

-- Every tick: leave room in each generator's buffer for exactly this tick's allowed input.
function M.tick_inputs()
  for _, sh in pairs(storage.shields) do
    local e = sh.entity
    if e.valid then meter(e) end
  end
end

return M
