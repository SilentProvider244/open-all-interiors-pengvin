-- The game's own lists of doors and interiors (1.0.2.1), read only, through vise.memory.
-- Added in the PengVIn port. What is read is checked; when it does not look right, ok is false and the
-- mod searches for doors the way it did before.
local List = {}
List.__index = List

local GROUPS = 0x7C22880 -- u32 how many groups, u32 how many doors, u64 the first group
local GROUP = 0x110 -- 16 bytes (below 0x80: used), then 16 pairs of a door's number and its record
local OBJECTS = 0xABBE2E8 -- u64 -> u64 the first object, u32 its size, u32 how many fit
local NO_OBJECT = 0x1FFFF
local ROOMS = 0x9E576C8 -- u64 -> the list of interiors
local ROOM = 336
local ROOMS_A_READ = 12 -- 4032 bytes, a read takes 4096 at most
local GROUPS_A_TICK = 2 -- about a second for all

List.LOCKED = 0x1
List.STUCK = 0x200000 -- _IS_STUCK_DOOR: shut also when it is not locked
List.UNLOCK_OVERRIDE = 0x80000 -- with this and without STUCK a locked door counts as open
List.BREAKABLE = 0x1FC2 -- what a shut house has that can be broken into

local function u64(b: buffer, at: number): number
    return buffer.readu32(b, at) + buffer.readu32(b, at + 4) * 4294967296
end

local function pointer(v: number): boolean
    return v > 0x10000 and v < 0x800000000000
end

function List.new(read: (number, number) -> buffer?, base: number)
    return setmetatable({
        read = read, base = base, ok = true, why = "", at = 0, groups = 0, total = 0, rounds = 0,
        rooms = {} :: { { number } }, new_rooms = {} :: { { number } }, room_at = 0, rooms_done = false,
    }, List)
end

function List:fail(why: string)
    self.ok, self.why = false, why
end

function List:objects(): (number, number, number)
    local p = self.read(self.base + OBJECTS, 8)
    local list = if p and pointer(u64(p, 0)) then self.read(u64(p, 0), 16) else nil
    if list == nil then
        return 0, 0, 0
    end
    return u64(list, 0), buffer.readu32(list, 8), buffer.readu32(list, 12)
end

-- The doors of the next groups that are in the world within radius of x, y:
-- { key, flags, x, y, z }. key is the door's number, as the game's functions take it.
function List:near(x: number, y: number, radius: number): { { any } }
    local out = {}
    local head = self.read(self.base + GROUPS, 16)
    if head == nil then
        self:fail("the door list cannot be read")
        return out
    end
    local groups, total, first = buffer.readu32(head, 0), buffer.readu32(head, 4), u64(head, 8)
    if groups == 0 or total == 0 then
        return out -- no world yet
    end
    if groups > 0x1000 or bit32.band(groups, groups - 1) ~= 0 or total > groups * 16 or not pointer(first) then
        self:fail("the door list is not where it is in 1.0.2.1")
        return out
    end
    self.groups, self.total = groups, total
    local base, size, most = self:objects()
    if not pointer(base) or size < 0xF8 or size > 0x4000 then
        self:fail("the object list is not where it is in 1.0.2.1")
        return out
    end
    for _ = 1, math.min(GROUPS_A_TICK, groups) do
        local group = self.read(first + (self.at % groups) * GROUP, GROUP)
        self.at += 1
        if self.at >= groups then
            self.at = 0
            self.rounds += 1
        end
        if group ~= nil then
            for i = 0, 15 do
                if buffer.readu8(group, i) < 0x80 then
                    local pair = 16 + 16 * i
                    local record = self.read(u64(group, pair + 8), 0x38)
                    local object = if record then bit32.band(buffer.readu32(record, 0x2C), NO_OBJECT) else NO_OBJECT
                    if object ~= NO_OBJECT and object < most then
                        local p = self.read(base + object * size + 0xF0, 8)
                        local place = if p and pointer(u64(p, 0)) then self.read(u64(p, 0), 12) else nil
                        if place ~= nil then
                            local dx, dy, dz = buffer.readf32(place, 0), buffer.readf32(place, 4), buffer.readf32(place, 8)
                            if (dx - x) ^ 2 + (dy - y) ^ 2 < radius * radius then
                                table.insert(out, {
                                    string.format("0x%08X%08X", buffer.readu32(group, pair + 4), buffer.readu32(group, pair)),
                                    buffer.readu32(record :: buffer, 0x34), dx, dy, dz,
                                })
                            end
                        end
                    end
                end
            end
        end
    end
    return out
end

-- A few interiors more, until all are known: their boxes in the world.
function List:rooms_tick()
    if self.rooms_done then
        return
    end
    local p = self.read(self.base + ROOMS, 8)
    local head = if p and pointer(u64(p, 0)) then self.read(u64(p, 0), 0x34) else nil
    if head == nil then
        return
    end
    local first, size, most = u64(head, 0), buffer.readu32(head, 8), buffer.readu32(head, 12)
    if not pointer(first) or size ~= ROOM or most > 0x10000 then
        self.rooms_done = true -- not known: no door counts as one of an interior
        return
    end
    local count = math.min(ROOMS_A_READ, most - self.room_at)
    local bytes = if count > 0 then self.read(first + self.room_at * ROOM, count * ROOM) else nil
    for i = 0, if bytes then count - 1 else -1 do
        local at, b = i * ROOM, bytes :: buffer
        local x1, y1, z1 = buffer.readf32(b, at + 0x70), buffer.readf32(b, at + 0x74), buffer.readf32(b, at + 0x78)
        local x2, y2, z2 = buffer.readf32(b, at + 0x80), buffer.readf32(b, at + 0x84), buffer.readf32(b, at + 0x88)
        if x2 > x1 and y2 > y1 and z2 > z1 and x2 - x1 < 500 and y2 - y1 < 500 then
            table.insert(self.new_rooms, { x1, y1, z1, x2, y2, z2 })
        end
    end
    self.room_at += ROOMS_A_READ
    if self.room_at >= most then
        self.rooms, self.new_rooms, self.room_at, self.rooms_done = self.new_rooms, {}, 0, true
    end
end

-- Whether a door hangs in an interior or in its outer wall.
function List:at_room(x: number, y: number, z: number): boolean
    for _, r in ipairs(self.rooms) do
        if x > r[1] - 1 and x < r[4] + 1 and y > r[2] - 1 and y < r[5] + 1 and z > r[3] - 1.5 and z < r[6] + 1 then
            return true
        end
    end
    return false
end

return List
