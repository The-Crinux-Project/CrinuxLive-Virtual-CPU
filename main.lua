-- these files might need changin'
bootFile = "main.casm"

local timerStart = 0
cpuHz = 60000
cycleMs = 1000 / cpuHz
maxCyclesPerFrame = math.floor(cpuHz / 4)
emulatedTime = 0
cycleDebt = 0

function love.load()
    local casm = tostring(love.filesystem.read(bootFile))
    local assembled, startAdr, faultAdr = assemble(casm)

    globalStartAdr = startAdr
    globalFaultAdr = faultAdr
    timerStart = love.timer.getTime()
    loadBin(assembled, startAdr, 1)
    loadFile(bootFile)
    resetCpu()
    stepCpu(1000)
end

function love.update(dt)
    if halted then
        return
    end

    fileRefresh()

    cycleDebt = cycleDebt + (cpuHz * dt)

    local budget = math.floor(cycleDebt)
    cycleDebt = cycleDebt - budget

    if budget > maxCyclesPerFrame then
        budget = maxCyclesPerFrame
    end

    if budget > 0 then
        stepCpu(budget)
    end
end

pc = 0
sp = 0
returnAdr = nil
reg = {}
halted = true
flags = {
    z = false,
    n = false,
}
ring = 1
ringFrames = {}
returnStack = {}
appTable = 60000
appData = 40000
appPage = 2048

fileBase = 10000000
fileName = nil
fileText = ""
fileLength = 0
fileMemory = {}

for i = 1, 24 do
    table.insert(reg, 0)
end

memSize = 65536
ioBase = 100000
ioMax = 110000
ioMemory = {}
ioWritten = {}

for i = 1, 4 do
    ioMemory[i] = "00000000"
end
memory = {}
dmemory = {}

for i = 0, ioMax - 1 do
    memory[i] = "00000000"
end

local stackBase = memSize - 1
local lastAvMemory = memSize - 1

--so so many helper funcstions
function decimalToBinary(input)
    local result = ""
    for i = 8 - 1, 0, -1 do
        local bit = math.floor(input / (2 ^ i)) % 2
        result = result .. bit
    end
    return tostring(result)
end

function decimalToBinary32(input)
    input = input % 4294967296
    local result = ""
    for i = 32 - 1, 0, -1 do
        local bit = math.floor(input / (2 ^ i)) % 2
        result = result .. bit
    end
    return tostring(result)
end

function decimalToBinary16(input)
    input = input % 65536
    local result = ""
    for i = 16 - 1, 0, -1 do
        local bit = math.floor(input / (2 ^ i)) % 2
        result = result .. bit
    end
    return tostring(result)
end

function binaryToDecimal(input)
    local result = 0
    for i = 1, #input do
        local bit = tonumber(input:sub(i, i))
        result = result * 2 + bit
    end
    return result
end

function binary32ToDecimal(input)
    local result = 0
    for i = 1, 32 do
        local bit = tonumber(input:sub(i, i))
        result = result * 2 + bit
    end
    return result
end

function letterToBinary(input)
    local result = ""

    for i = 1, #input do
        local decimal = input:byte(i)
        result = result .. decimalToBinary(decimal)
    end

    return result
end

function binaryToLetter(input)
    assert(#input % 8 == 0, "No")
    assert(input:match("^[01]+$"), "No")

    local result = ""

    for i = 1, #input, 8 do
        local byte = input:sub(i, i + 7)
        result = result .. string.char(binaryToDecimal(byte))
    end

    return result
end
local bitlib = nil
do
    local ok, lib = pcall(require, "bit")
    if ok and type(lib) == "table" and lib.band then
        bitlib = lib
    end
end

local function u32(n)
    return n % 4294967296
end

local function band32(a, b)
    if bitlib then return u32(bitlib.band(a, b)) end
    a, b = u32(a), u32(b)
    local result, place = 0, 1
    for i = 1, 32 do
        local abit, bbit = a % 2, b % 2
        if abit == 1 and bbit == 1 then result = result + place end
        a, b = (a - abit) / 2, (b - bbit) / 2
        place = place * 2
    end
    return result
end

local function bor32(a, b)
    if bitlib then return u32(bitlib.bor(a, b)) end
    a, b = u32(a), u32(b)
    local result, place = 0, 1
    for i = 1, 32 do
        local abit, bbit = a % 2, b % 2
        if abit == 1 or bbit == 1 then result = result + place end
        a, b = (a - abit) / 2, (b - bbit) / 2
        place = place * 2
    end
    return result
end

local function bxor32(a, b)
    if bitlib then return u32(bitlib.bxor(a, b)) end
    a, b = u32(a), u32(b)
    local result, place = 0, 1
    for i = 1, 32 do
        local abit, bbit = a % 2, b % 2
        if abit ~= bbit then result = result + place end
        a, b = (a - abit) / 2, (b - bbit) / 2
        place = place * 2
    end
    return result
end

local function bnot32(a)
    if bitlib then return u32(bitlib.bnot(a)) end
    return 4294967295 - u32(a)
end

function memRead(address)
    if address >= fileBase then
        return fileMemory[address - fileBase + 1] or "00000000"

    elseif address > 999999 then
        return dmemory[address - 999999]

    elseif address >= ioBase and address < ioBase + 1000 then
        return ioMemory[address - ioBase + 1] or "00000000"

    else
        return memory[address] or "00000000"
    end
end

function memRead32(address)
    return memRead(address)..memRead(address+1)..memRead(address+2)..memRead(address+3)
end

function memWrite(address, value)
    assert(type(value) == "string" and #value == 8 and value:match("^[01]+$"), "No: memWrite error")

    if address >= fileBase then
        fileWrite(address - fileBase + 1, binaryToDecimal(value))
    elseif address > 999999 then
        dmemory[address - 999999] = value
    elseif address >= ioBase and address < ioBase + 1000 then
        ioMemory[address - ioBase + 1] = value
        ioWritten[address - ioBase + 1] = true
    else
        memory[address] = value
    end
end

function memWrite32(address, value)
    local binary = decimalToBinary32(value)

    for i = 0, 3 do
        memWrite(address + i, binary:sub(i * 8 + 1, i * 8 + 8))
    end
end

function memAllowed(address)
    if ring == 1 then
        return true
    end

    if address >= ioBase then
        return true
    end

    local offset = address - reg[23]

    return offset >= 0 and offset < reg[24]
end

function memWritable(address)
    if not memAllowed(address) then
        return false
    end

    if ring == 2 and address < ioBase and address >= reg[21] and address < reg[22] then
        return false
    end

    return true
end

function toSigned32(value)
    value = value % 4294967296

    if value >= 2147483648 then
        value = value - 4294967296
    end

    return value
end

function toUnsigned32(value)
    return value % 4294967296
end

function updateTimer()
    local elapsed = math.floor(emulatedTime) % 4294967296

    local binary = decimalToBinary32(elapsed)

    for i = 0, 3 do
        local byte = binary:sub(i * 8 + 1, i * 8 + 8)
        memWrite(ioBase + 28 + i, byte)
    end
end

local keyGroups = {
    {15, "up", "down", "left", "right"},
    {20, "space", "lshift"},
    {22, "return", "backspace", "escape", "tab"},
    {26, "lctrl", "lalt"},
    {34, "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
         "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z"},
    {60, "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"},
}

local keyAlias = {
    rshift = "lshift",
    rctrl = "lctrl",
    ralt = "lalt",
}

local keyCode = {
    up = 128,
    down = 129,
    left = 130,
    right = 131,
    space = 32,
    ["return"] = 13,
    backspace = 8,
    escape = 27,
    tab = 9,
    delete = 127,
    kp0 = 48,
    kp1 = 49,
    kp2 = 50,
    kp3 = 51,
    kp4 = 52,
    kp5 = 53,
    kp6 = 54,
    kp7 = 55,
    kp8 = 56,
    kp9 = 57,
    ["kp."] = 46,
    ["kp,"] = 44,
    ["kp/"] = 47,
    ["kp*"] = 42,
    ["kp-"] = 45,
    ["kp+"] = 43,
    ["kp="] = 61,
    kpenter = 13,
}

local shiftSymbol = {
    ["1"] = "!", ["2"] = "@", ["3"] = "#", ["4"] = "$", ["5"] = "%",
    ["6"] = "^", ["7"] = "&", ["8"] = "*", ["9"] = "(", ["0"] = ")",
    ["-"] = "_", ["="] = "+", ["["] = "{", ["]"] = "}", ["\\"] = "|",
    [";"] = ":", ["'"] = '"', [","] = "<", ["."] = ">", ["/"] = "?", ["`"] = "~",
}

local keyAddress = {}
local keyOrder = {}

for g = 1, #keyGroups do
    local group = keyGroups[g]

    for i = 2, #group do
        keyAddress[group[i]] = ioBase + group[1] + (i - 2)
        keyOrder[#keyOrder + 1] = group[i]
    end
end

local keysDown = {}
local keyQueue = {}
local keyQueueSize = 16
local droppedKeys = 0

local function keyByte(key)
    if #key == 1 then
        local char = key

        if keysDown["lshift"] then
            char = shiftSymbol[key] or char:upper()
        end

        return char:byte()
    end

    return keyCode[key] or 0
end

local function isText(code)
    return (code >= 32 and code <= 126) or code == 13 or code == 8 or code == 9 or code == 27 or code == 127
end

local function queueKey(code)
    if #keyQueue >= keyQueueSize then
        droppedKeys = droppedKeys + 1
        memWrite(ioBase + 33, decimalToBinary(droppedKeys % 256))
        return
    end

    keyQueue[#keyQueue + 1] = code
    memWrite(ioBase + 12, decimalToBinary(#keyQueue))
    memWrite(ioBase + 13, decimalToBinary(keyQueue[1]))
end

function clearKeyQueue()
    keyQueue = {}
    droppedKeys = 0
    memWrite(ioBase + 12, decimalToBinary(0))
    memWrite(ioBase + 13, decimalToBinary(0))
    memWrite(ioBase + 14, decimalToBinary(0))
    memWrite(ioBase + 33, decimalToBinary(0))
end

local function anyKeyDown()
    for i = 1, #keyOrder do
        if keysDown[keyOrder[i]] then
            return 1
        end
    end

    return 0
end

function love.keypressed(key)
    key = keyAlias[key] or key
    keysDown[key] = true

    if keyAddress[key] then
        memWrite(keyAddress[key], decimalToBinary(1))
    end

    local code = keyByte(key)

    if code ~= 0 then
        memWrite(ioBase + 11, decimalToBinary(code))

        if isText(code) then
            queueKey(code)
        end
    end

    memWrite(ioBase + 19, decimalToBinary(1))
end

function love.keyreleased(key)
    key = keyAlias[key] or key
    keysDown[key] = nil

    if keyAddress[key] then
        memWrite(keyAddress[key], decimalToBinary(0))
    end

    memWrite(ioBase + 19, decimalToBinary(anyKeyDown()))
end

function love.focus(focused)
    if focused then
        return
    end

    keysDown = {}

    for i = 1, #keyOrder do
        memWrite(keyAddress[keyOrder[i]], decimalToBinary(0))
    end

    memWrite(ioBase + 19, decimalToBinary(0))
end

memWrite(ioBase + 32, decimalToBinary(keyQueueSize))


-- drawing

local frame = {}
local pixelAt = {}
local frameCanvas = nil
local frameDirty = true

local function pixelKey(x, y)
    return tostring(x) .. ":" .. tostring(y)
end

local function rebuildPixelIndex()
    pixelAt = {}
    for i = 1, #frame do
        local pixel = frame[i]
        pixelAt[pixelKey(pixel.x, pixel.y)] = i
    end
end

local function copyColor(color)
    color = color or {1, 1, 1, 1}
    return {color[1] or 1,color[2] or 1,color[3] or 1,color[4] or 1}
end

local function currentPixelSize()
    local size = math.floor(reg[20] or 1)

    if size < 1 then
        size = 1
    end

    return size
end

function pushPixel(x, y, color, size)
    color = copyColor(color)
    frameDirty = true

    if size == nil then
        size = currentPixelSize()
    end

    local key = pixelKey(x, y)
    local existing = pixelAt[key]

    if existing then
        frame[existing].color = color
        frame[existing].size = size
        return frame[existing]
    end

    local pixel = {x = x, y = y, color = color, size = size}
    frame[#frame + 1] = pixel
    pixelAt[key] = #frame
    return pixel
end

function popPixel()
    local pixel = table.remove(frame)
    if pixel then
        pixelAt[pixelKey(pixel.x, pixel.y)] = nil
        frameDirty = true
    end
    return pixel
end

function removePixel(x, y)
    local index = pixelAt[pixelKey(x, y)]
    if not index then
        return nil
    end
    local removed = table.remove(frame, index)
    rebuildPixelIndex()
    frameDirty = true
    return removed
end

function clearFrame()
    frame = {}
    pixelAt = {}
    frameDirty = true
end

function setPixel(x, y, color)
    return pushPixel(x, y, color)
end

local stamp = {}

function stampBind(pixels)
    local newStamp = {}
    for i, pixel in ipairs(pixels) do
        newStamp[i] = {pixel[1], pixel[2],pixel[3] == nil and 1 or pixel[3],pixel[4] == nil and 1 or pixel[4],pixel[5] == nil and 1 or pixel[5],pixel[6] == nil and 1 or pixel[6]}
    end

    stamp = newStamp
    return #stamp
end

function stampPush()
    local offsetX = reg[18] or 0
    local offsetY = reg[19] or 0
    for i = 1, #stamp do
        local pixel = stamp[i]
        pushPixel(pixel[1] + offsetX,pixel[2] + offsetY,{pixel[3], pixel[4], pixel[5], pixel[6]})
    end
end

function stampPop()
    local removed = 0
    for i = 1, #stamp do
        if popPixel() then
            removed = removed + 1
        else
            break
        end
    end
    return removed
end

function stampClear()
    stamp = {}
end

function stampAdd(x, y, color)
    stamp[#stamp + 1] = {x, y,color[1], color[2], color[3], color[4] or 1}
end

function stampPopPixel()
    return table.remove(stamp)
end

function buildFrame()
    local width = math.max(1, math.floor(love.graphics.getWidth()))
    local height = math.max(1, math.floor(love.graphics.getHeight()))

    if frameCanvas == nil or frameCanvas:getWidth() ~= width or frameCanvas:getHeight() ~= height then
        frameCanvas = love.graphics.newCanvas(width, height)
    end

    love.graphics.setCanvas(frameCanvas)
    love.graphics.clear(love.graphics.getBackgroundColor())

    for i = 1, #frame do
        local p = frame[i]
        local pixelSize = p.size or 1

        love.graphics.setColor(p.color)
        love.graphics.rectangle("fill",(p.x - 1)*pixelSize,(p.y - 1)*pixelSize,pixelSize,pixelSize)
    end

    love.graphics.setCanvas()
    love.graphics.setColor(1, 1, 1, 1)
    frameDirty = false
end

function love.draw()
    if frameDirty or frameCanvas == nil then
        buildFrame()
    end

    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.draw(frameCanvas, 0, 0)
end

function love.resize()
    frameDirty = true
end

local nextFree = 1

function loadBin(bin,startAdr,at)
    bin = string.gsub(bin, "%s+", "")
    local binLength = #bin / 64

    if binLength > 255 then
        error("program too large: " .. binLength .. " instructions, the instruction counter is one byte")
    end

    if at == nil then
        at = nextFree
    end

    at = at + ((9 - (at % 8)) % 8)
    nextFree = at

    memWrite(nextFree, decimalToBinary(binLength))
    nextFree = nextFree + 1

    for i = 1, #bin, 64 do
        local instruction = string.sub(bin, i, i + 63)

        for j = 0, 7 do
            local byte = string.sub(instruction, j * 8 + 1, j * 8 + 8)
            memWrite(nextFree, byte)
            nextFree = nextFree + 1
        end
    end

    return at + 1, at + 1 + (binLength * 8)
end

function loadFile(path)
    fileName = path
    fileRefresh()

    return fileLength
end

function fileRefresh()
    if fileName == nil then
        return
    end

    local text = love.filesystem.read(fileName)

    if text == nil then
        text = ""
    end

    if text == fileText then
        return
    end

    fileText = text
    fileLength = #text
    fileMemory = {}

    for i = 1, #text do
        fileMemory[i] = decimalToBinary(text:byte(i))
    end
end

function fileWrite(index, byte)
    if fileName == nil then
        return
    end

    if index > fileLength then
        fileLength = index
    end

    fileMemory[index] = decimalToBinary(byte)

    local out = {}

    for i = 1, fileLength do
        out[i] = string.char(binaryToDecimal(fileMemory[i] or "00000000"))
    end

    fileText = table.concat(out)
    love.filesystem.write(fileName, fileText)
end

function loadApp(bin, startAdr)
    local codeBase, codeLimit = loadBin(bin, startAdr)
    local index = binaryToDecimal(memRead(appTable))
    local entry = appTable + 4 + (index * 24)

    memWrite(appTable, decimalToBinary(index + 1))
    memWrite32(entry, (codeBase - 2) / 8)
    memWrite32(entry + 4, codeBase)
    memWrite32(entry + 8, codeLimit)
    memWrite32(entry + 12, appData + (index * appPage))
    memWrite32(entry + 16, appPage)
    memWrite32(entry + 20, 0)

    return index
end

function resetCpu()
    if globalStartAdr == nil then
        error("cannot start the CPU: the program has no START label")
    end

    pc = globalStartAdr / 8
    sp = 0
    emulatedTime = 0
    cycleDebt = 0
    reg = {}

    for i = 1, 24 do
        table.insert(reg, 0)
    end

    flags = {
        z = false,
        n = false,
    }
    returnAdr = nil
    ringFrames = {}
    returnStack = {}
    halted = false
    ring = 1
    clearKeyQueue()
end

local printMass = {}
table.insert(printMass, "")

local function writeOut(text)
    io.write(text)

    if io.stdout then
        io.stdout:flush()
    end
end

function tick()
-- io:
    -- io for adding integers
    if ioWritten[1] then
        local io1 = binaryToDecimal(memRead(ioBase) or "00000000")
        printMass[#printMass] = printMass[#printMass] .. io1
        memWrite(ioBase, decimalToBinary(0))
        ioWritten[1] = nil
    end
    -- io for adding letters
    local io2 = memRead(ioBase + 1) or "00000000"
    if binaryToDecimal(io2) ~= 0 then
        printMass[#printMass] = printMass[#printMass] .. binaryToLetter(io2)
        memWrite(ioBase + 1, decimalToBinary(0))
    end
    -- io for adding a new line
    if binaryToDecimal(memRead(ioBase + 2) or "00000000") ~= 0 then
        table.insert(printMass, "")
        memWrite(ioBase + 2, decimalToBinary(0))
    end
    -- io for sending print
    if binaryToDecimal(memRead(ioBase + 3) or "00000000") ~= 0 then
        for i = 1, #printMass do
            print(printMass[i])
        end

        if io.stdout then
            io.stdout:flush()
        end

        printMass = {}
        table.insert(printMass, "")
        memWrite(ioBase + 3, decimalToBinary(0))
    end
    -- io for live letters
    local liveLetter = memRead(ioBase + 4) or "00000000"
    if binaryToDecimal(liveLetter) ~= 0 then
        liveLetter = binaryToLetter(liveLetter)
        printMass[#printMass] = printMass[#printMass] .. liveLetter
        writeOut(liveLetter)
        memWrite(ioBase + 4, decimalToBinary(0))
    end
    -- io for backspace
    if binaryToDecimal(memRead(ioBase + 5) or "00000000") ~= 0 then
        if #printMass[#printMass] > 0 then
            printMass[#printMass] = printMass[#printMass]:sub(1, -2)
            writeOut("\b \b")
        end
        memWrite(ioBase + 5, decimalToBinary(0))
    end
    -- io for deleting the last printed letter
    if binaryToDecimal(memRead(ioBase + 6) or "00000000") ~= 0 then
        writeOut("\b \b")
        memWrite(ioBase + 6, decimalToBinary(0))
    end
    -- io for deleting the last printed line
    if binaryToDecimal(memRead(ioBase + 7) or "00000000") ~= 0 then
        writeOut("\27[1A\27[2K")
        memWrite(ioBase + 7, decimalToBinary(0))
    end
    -- io for a live new line
    if binaryToDecimal(memRead(ioBase + 8) or "00000000") ~= 0 then
        writeOut("\n")
        printMass[#printMass] = ""
        memWrite(ioBase + 8, decimalToBinary(0))
    end
    -- ios for timing
    updateTimer()
    if binaryToDecimal(memRead(ioBase + 14) or "00000000") ~= 0 then
        table.remove(keyQueue, 1)
        memWrite(ioBase + 14, decimalToBinary(0))
        memWrite(ioBase + 12, decimalToBinary(#keyQueue))
        memWrite(ioBase + 13, decimalToBinary(keyQueue[1] or 0))
    end
-- display:
    -- d for pushing stamp onto frame
    if binaryToDecimal(memRead(1000000) or "00000000") ~= 0 then
        stampPush()
        memWrite(1000000, decimalToBinary(0))
    end
    -- d for popping stamp from frame
    if binaryToDecimal(memRead(1000001) or "00000000") ~= 0 then
        stampPop()
        memWrite(1000001, decimalToBinary(0))
    end
    -- d for clearing entire frame
    if binaryToDecimal(memRead(1000002) or "00000000") ~= 0 then
        clearFrame()
        memWrite(1000002, decimalToBinary(0))
    end
    -- d for pushing current pixel onto stamp
    if binaryToDecimal(memRead(1000009) or "00000000") ~= 0 then
        local x = binaryToDecimal(memRead(1000003) or "00000000")
        local y = binaryToDecimal(memRead(1000004) or "00000000")
        local r = binaryToDecimal(memRead(1000005) or "00000000") / 255
        local g = binaryToDecimal(memRead(1000006) or "00000000") / 255
        local b = binaryToDecimal(memRead(1000007) or "00000000") / 255
        local a = binaryToDecimal(memRead(1000008) or "00000000") / 255
        stampAdd(x, y, {r, g, b, a})
        memWrite(1000009, decimalToBinary(0))
    end
    -- d for poping last pixel off stamp
    if binaryToDecimal(memRead(1000010) or "00000000") ~= 0 then
        stampPopPixel()
        memWrite(1000010, decimalToBinary(0))
    end
    -- d to clear entire stamp
    if binaryToDecimal(memRead(1000011) or "00000000") ~= 0 then
        stampClear()
        memWrite(1000011, decimalToBinary(0))
    end
end

function codeTarget(target)
    if ring == 2 then
        return ((reg[21] - 2) / 8) + target
    end

    return target
end

function editRegister(registerNumber, value)
    if ring == 2 and registerNumber > 19 then
        return
    end

    reg[registerNumber + 1] = value
end

function saveFrame(returnPc)
    local savedReg = {}

    for i = 1, 24 do
        savedReg[i] = reg[i]
    end

    table.insert(ringFrames, {
        pc = returnPc,
        sp = sp,
        returnAdr = returnAdr,
        returnStack = returnStack,
        z = flags.z,
        n = flags.n,
        reg = savedReg,
    })
end

function enterKernel(entry, returnPc)
    saveFrame(returnPc)
    ring = 1
    returnAdr = nil
    returnStack = {}
    pc = entry
    return true
end

function leaveKernel()
    local frame = table.remove(ringFrames)

    if frame == nil then
        return false
    end

    ring = 2
    pc = frame.pc
    sp = frame.sp
    returnAdr = frame.returnAdr
    returnStack = frame.returnStack
    flags.z = frame.z
    flags.n = frame.n

    for i = 2, 20 do
        reg[i] = frame.reg[i]
    end

    return true
end

function fault(code)
    if globalFaultAdr == nil then
        return false
    end

    saveFrame(pc)
    ring = 1
    returnAdr = nil
    returnStack = {}
    reg[1] = code
    pc = globalFaultAdr / 8

    return true
end

function stepCpu(amt)
    local used = 0

    while used < amt do
        local jumped = false

        local instructionCount = binaryToDecimal(memory[1])

        if ring == 1 and pc >= instructionCount then
            halted = true
            break
        end

        local adr = (pc * 8) + 2

        if ring == 2 and (adr < reg[21] or adr >= reg[22]) then
            if globalFaultAdr == nil then
                error("no: ring error; code outside of the code limit")
            end

            fault(3)
            jumped = true
            adr = (pc * 8) + 2
        end

        local instruct = binaryToDecimal(memory[adr])
        if instruct == 1 then
            local regAddress = (pc * 8) + 3
            local valAddress = (pc * 8) + 4
            local registerNumber = binaryToDecimal(memRead(regAddress))
            local value = binaryToDecimal(memRead32(valAddress))
            editRegister(registerNumber, toUnsigned32(value))
        elseif instruct == 2 then
            local regAdr1 = (pc * 8) + 3
            local regAdr2 = (pc * 8) + 4
            local regAdr3 = (pc * 8) + 5
            local reg1 = binaryToDecimal(memRead(regAdr1))
            local reg2 = binaryToDecimal(memRead(regAdr2))
            local reg3 = binaryToDecimal(memRead(regAdr3))

            editRegister(reg1, toSigned32(reg[reg2 + 1] + reg[reg3 + 1]))

        elseif instruct == 3 then
            local regAdr1 = (pc * 8) + 3
            local regAdr2 = (pc * 8) + 4
            local regAdr3 = (pc * 8) + 5
            local reg1 = binaryToDecimal(memRead(regAdr1))
            local reg2 = binaryToDecimal(memRead(regAdr2))
            local reg3 = binaryToDecimal(memRead(regAdr3))

            editRegister(reg1, toSigned32(reg[reg2 + 1] - reg[reg3 + 1]))
        elseif instruct == 4 then
            local regAddress1 = (pc * 8) + 3
            local regAddress2 = (pc * 8) + 4
            local registerNumber1 = binaryToDecimal(memRead(regAddress1))
            local registerNumber2 = binaryToDecimal(memRead(regAddress2))
            editRegister(registerNumber1, reg[registerNumber2 + 1])

        elseif instruct == 5 then
            local target = binaryToDecimal(memRead32((pc * 8) + 3))

            if ring == 2 then
                jumped = enterKernel(target, pc + 1)
            else
                returnAdr = pc + 1
                table.insert(returnStack, returnAdr)
                pc = target
                jumped = true
            end

        elseif instruct == 6 then
            local value = binaryToDecimal(memRead32((pc * 8) + 3))
            pc = codeTarget(value)
            jumped = true

        elseif instruct == 7 then
            local status = binaryToDecimal(memRead((pc * 8) + 5))
            local v1 = binaryToDecimal(memRead((pc * 8) + 3))
            local v2 = binaryToDecimal(memRead((pc * 8) + 4))
            local o

            if status == 1 then
                o = reg[v1 + 1] - v2
            elseif status == 2 then
                o = v1 - reg[v2 + 1]
            elseif status == 3 then
                o = reg[v1 + 1] - reg[v2 + 1]
            else
                o = v1 - v2
            end

            flags.z = (o == 0)
            flags.n = (o < 0)

        elseif instruct == 8 then
            local target = binaryToDecimal(memRead32((pc * 8) + 3))
            if flags.z == true then
                pc = codeTarget(target)
                jumped = true
            end

        elseif instruct == 9 then
            local target = binaryToDecimal(memRead32((pc * 8) + 3))
            if flags.z == false then
                pc = codeTarget(target)
                jumped = true
            end

        elseif instruct == 10 then
            local target = binaryToDecimal(memRead32((pc * 8) + 3))
            if flags.n == true then
                pc = codeTarget(target)
                jumped = true
            end

        elseif instruct == 11 then
            local target = binaryToDecimal(memRead32((pc * 8) + 3))
            if flags.n == false then
                pc = codeTarget(target)
                jumped = true
            end

        elseif instruct == 12 then
            returnAdr = pc + 1
            table.insert(returnStack, returnAdr)
            local target = binaryToDecimal(memRead32((pc * 8) + 3))
            pc = codeTarget(target)
            jumped = true

        elseif instruct == 13 then
            pc = returnAdr
            returnAdr = table.remove(returnStack)
            jumped = true

        elseif instruct == 14 then
            local address = binaryToDecimal(memRead32((pc * 8) + 3))
            local reg1 = binaryToDecimal(memRead((pc * 8) + 7))
            local status = binaryToDecimal(memRead((pc * 8) + 8))

            if status == 2 then
                address = reg[address + 1]
            end

            if memAllowed(address) then
                editRegister(reg1, binaryToDecimal(memRead(address)))
            else
                jumped = fault(2)
            end

        elseif instruct == 15 then
            local address = binaryToDecimal(memRead32((pc * 8) + 3))
            local value = binaryToDecimal(memRead((pc * 8) + 7))
            local status = binaryToDecimal(memRead((pc * 8) + 8))

            if status == 1 or status == 3 then
                address = reg[address + 1]
            end

            if status == 2 or status == 3 then
                value = reg[value + 1] % 256
            end

            if memWritable(address) then
                memWrite(address, decimalToBinary(value))
            else
                jumped = fault(1)
            end

        elseif instruct == 16 then
            if ring == 1 then
                local regAddress = (pc * 8) + 3
                local registerNumber = binaryToDecimal(memRead(regAddress))

                if sp <= 0 then
                    error("stack underflow")
                end

                local address = stackBase - (sp * 4) + 1

                editRegister(registerNumber, binary32ToDecimal(memRead32(address)))
                sp = sp - 1
            end

        elseif instruct == 17 then
            if ring == 1 then
                local regAddress = (pc * 8) + 3
                local registerNumber = binaryToDecimal(memRead(regAddress))

                if (sp + 1) * 4 > stackBase then
                    error("Stack overflow")
                end

                sp = sp + 1
                local binary = decimalToBinary32(reg[registerNumber + 1])
                local address = stackBase - (sp * 4) + 1

                for i = 0, 3 do
                    memWrite(address + i, binary:sub(i * 8 + 1, i * 8 + 8))
                end
            end

        elseif instruct == 18 then
            local regAdr1 = (pc * 8) + 3
            local regAdr2 = (pc * 8) + 4
            local regAdr3 = (pc * 8) + 5
            local reg1 = binaryToDecimal(memRead(regAdr1))
            local reg2 = binaryToDecimal(memRead(regAdr2))
            local reg3 = binaryToDecimal(memRead(regAdr3))
            editRegister(reg1, band32(reg[reg2 + 1], reg[reg3 + 1]))

        elseif instruct == 19 then
            local regAddress = (pc * 8) + 3
            local registerNumber = binaryToDecimal(memRead(regAddress))
            editRegister(registerNumber, bnot32(reg[registerNumber + 1]))

        elseif instruct == 20 then
            local regAdr1 = (pc * 8) + 3
            local regAdr2 = (pc * 8) + 4
            local regAdr3 = (pc * 8) + 5
            local reg1 = binaryToDecimal(memRead(regAdr1))
            local reg2 = binaryToDecimal(memRead(regAdr2))
            local reg3 = binaryToDecimal(memRead(regAdr3))
            editRegister(reg1, bor32(reg[reg2 + 1], reg[reg3 + 1]))

        elseif instruct == 21 then
            local regAdr1 = (pc * 8) + 3
            local regAdr2 = (pc * 8) + 4
            local regAdr3 = (pc * 8) + 5
            local reg1 = binaryToDecimal(memRead(regAdr1))
            local reg2 = binaryToDecimal(memRead(regAdr2))
            local reg3 = binaryToDecimal(memRead(regAdr3))
            editRegister(reg1, bxor32(reg[reg2 + 1], reg[reg3 + 1]))

        elseif instruct == 22 then
            local regAddress = (pc * 8) + 3
            local registerNumber = binaryToDecimal(memRead(regAddress))
            editRegister(registerNumber, reg[registerNumber + 1] + 1)

        elseif instruct == 23 then
            local regAddress = (pc * 8) + 3
            local registerNumber = binaryToDecimal(memRead(regAddress))
            editRegister(registerNumber, reg[registerNumber + 1] - 1)

        elseif instruct == 24 then
            local reg1 = binaryToDecimal(memRead((pc * 8) + 3))
            local reg2 = binaryToDecimal(memRead((pc * 8) + 4))
            local reg3 = binaryToDecimal(memRead((pc * 8) + 5))
            editRegister(reg1, reg[reg2 + 1] * reg[reg3 + 1])

        elseif instruct == 25 then
            local reg1 = binaryToDecimal(memRead((pc * 8) + 3))
            local reg2 = binaryToDecimal(memRead((pc * 8) + 4))
            local reg3 = binaryToDecimal(memRead((pc * 8) + 5))
            local divisor = reg[reg3 + 1]

            if divisor == 0 then
                error("no: div error; division by 0")
            end

            editRegister(reg1, math.modf(reg[reg2 + 1] / divisor))

        elseif instruct == 26 then
            local reg1 = binaryToDecimal(memRead((pc * 8) + 3))
            local reg2 = binaryToDecimal(memRead((pc * 8) + 4))
            local reg3 = binaryToDecimal(memRead((pc * 8) + 5))
            local divisor = reg[reg3 + 1]

            if divisor == 0 then
                error("no: mod error; division by 0")
            end

            editRegister(reg1, reg[reg2 + 1] % divisor)

        elseif instruct == 31 then
            local base = (pc * 8) + 2

            local dest = binaryToDecimal(memRead(base + 1))
            local source = binaryToDecimal(memRead32(base + 2))
            local position = binaryToDecimal(memRead(base + 6))
            local status = binaryToDecimal(memRead(base + 7))

            if status == 1 or status == 3 then
                source = reg[source + 1]
            end

            if status == 2 or status == 3 then
                position = reg[position + 1]
            end

            if position < 1 then
                error("no: sel error; position lower than 1")
            end

            local divisor = 10 ^ (position - 1)
            local digit = math.floor(math.abs(source) / divisor) % 10
            editRegister(dest, digit)



        elseif instruct == 28 then
            local address = binaryToDecimal(memRead32((pc * 8) + 3))
            local reg1 = binaryToDecimal(memRead((pc * 8) + 7))
            local status = binaryToDecimal(memRead((pc * 8) + 8))

            if status == 2 then
                address = reg[address + 1]
            end

            if memAllowed(address) then
                editRegister(reg1, binary32ToDecimal(memRead32(address)))
            else
                jumped = fault(2)
            end

        elseif instruct == 27 then
            local address = binaryToDecimal(memRead32((pc * 8) + 3))
            local sourceReg = binaryToDecimal(memRead((pc * 8) + 7))
            local status = binaryToDecimal(memRead((pc * 8) + 8))

            if status == 3 then
                address = reg[address + 1]
            end

            if memWritable(address) then
                local value = decimalToBinary32(reg[sourceReg + 1])

                for i = 0, 3 do
                    local byte = value:sub((i * 8) + 1, (i * 8) + 8)
                    memWrite(address + i, byte)
                end
            else
                jumped = fault(1)
            end

        elseif instruct == 29 then
            local start = binaryToDecimal(memRead((pc * 8) + 3) .. memRead((pc * 8) + 4))
            local dest = binaryToDecimal(memRead((pc * 8) + 5) .. memRead((pc * 8) + 6))
            local amount = binaryToDecimal(memRead((pc * 8) + 7))
            local status = binaryToDecimal(memRead((pc * 8) + 8))

            if status == 1 then
                amount = reg[amount + 1]
            end

            if ring == 1 then
                local block = {}

                for i = 0, amount - 1 do
                    block[i] = memRead(start + i)
                end

                for i = 0, amount - 1 do
                    memWrite(dest + i, block[i])
                end
            end

        elseif instruct == 32 then
            local address = binaryToDecimal(memRead32((pc * 8) + 3))
            local status = binaryToDecimal(memRead((pc * 8) + 7))

            if status == 2 then
                address = reg[address + 1]
                status = 1
            end

            if ring == 1 then
                if status == 1 then
                    table.remove(ringFrames)
                    ring = 2
                    sp = 0
                    returnAdr = nil
                    returnStack = {}
                    flags.z = false
                    flags.n = false

                    for i = 2, 20 do
                        reg[i] = 0
                    end

                    pc = address
                    jumped = true
                else
                    jumped = leaveKernel()
                end
            end

        elseif instruct == 255 then
            if ring == 2 then
                jumped = fault(4)
            end

            if not jumped then
                halted = true
                break
            end
        end

        if not jumped then
            pc = pc + 1
        end

        tick()

        used = used + 1
        emulatedTime = emulatedTime + cycleMs
    end
end


function assemble(casm, externals)
    local instructions = {}
    local output = ""
    local amt = 0
    local labels = {}
    local syslabels = {}
    local startAdr = nil
    local adr = 0
    local aliases = {}
    for line in string.gmatch(casm, "[^\n]+") do
        local instruction = line:match("^(.-);") or line
        instruction = instruction:match("^%s*(.-)%s*$")
        local label = string.match(instruction, "^([%w_]+):$")

        if instruction ~= "" then
            if label then
                if label:match("^SYS_") then
                    syslabels[label:sub(5)] = adr
                else
                    labels[label] = adr
                end
                if label == "START" then
                    startAdr = adr
                end
            elseif instruction:match("^ALI%s+") then
                local alias, targetLabel =string.match(instruction, "^ALI%s+([%w_]+)%s*,%s*([%w_]+)%s*$")
                table.insert(aliases,alias)
                aliases[alias] = targetLabel

            else
                table.insert(instructions, instruction)
                amt = amt + 1
                adr = adr + 8
            end
        end
    end

    local function resolveLabel(name)
        local target = labels[name]

        if target == nil and externals ~= nil then
            target = externals[name]
        end

        if target == nil and name ~= nil then
            target = syslabels[name]

            if target == nil and name:match("^SYS_") then
                target = syslabels[name:sub(5)]
            end
        end

        if target == nil then
            error("unknown label: " .. tostring(name))
        end

        return target
    end

    for i = 1, amt do
        local current = instructions[i]
        local before = #output
        local inst = string.match(current, "^(%S+)")

        if inst == "MOV" then
            local reg1, value1 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*(%S+)")
            reg1 = reg1:gsub("r", "")
            if reg1 == "SOX" then
                reg1 = decimalToBinary(17)
            elseif reg1 == "SOY" then
                reg1 = decimalToBinary(18)
            elseif reg1 == "SPS" then
                reg1 = decimalToBinary(19)
            elseif reg1 == "MCB" then
                reg1 = decimalToBinary(20)
            elseif reg1 == "MCL" then
                reg1 = decimalToBinary(21)
            elseif reg1 == "MDB" then
                reg1 = decimalToBinary(22)
            elseif reg1 == "MDL" then
                reg1 = decimalToBinary(23)
            else
                local registerNumber = tonumber((reg1:gsub("r", "")))
                if not registerNumber or registerNumber < 0 or registerNumber > 15 then
                    error("unknown register: " .. reg1)
                end
                reg1 = decimalToBinary(registerNumber)
            end
            value1 = decimalToBinary32(tonumber(value1) or (resolveLabel(value1) + 2))
            output = output .. "00000001" .. reg1 .. value1 .. "0000000000000000"

        elseif inst == "ADD" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output .. "00000010" .. reg1 .. reg2 .. reg3 .. "00000000000000000000000000000000"

        elseif inst == "SUB" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output .. "00000011" .. reg1 .. reg2 .. reg3 .. "00000000000000000000000000000000"

        elseif inst == "CPY" then
            local reg1, reg2 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*")
            if reg1 == "SOX" then
                reg1 = decimalToBinary(17)
            elseif reg1 == "SOY" then
                reg1 = decimalToBinary(18)
            elseif reg1 == "SPS" then
                reg1 = decimalToBinary(19)
            elseif reg1 == "MCB" then
                reg1 = decimalToBinary(20)
            elseif reg1 == "MCL" then
                reg1 = decimalToBinary(21)
            elseif reg1 == "MDB" then
                reg1 = decimalToBinary(22)
            elseif reg1 == "MDL" then
                reg1 = decimalToBinary(23)
            else
                local registerNumber = tonumber((reg1:gsub("r", "")))
                if not registerNumber or registerNumber < 0 or registerNumber > 15 then
                    error("unknown register: " .. reg1)
                end
                reg1 = decimalToBinary(registerNumber)
            end
            if reg2 == "SOX" then
                reg2 = decimalToBinary(17)
            elseif reg2 == "SOY" then
                reg2 = decimalToBinary(18)
            elseif reg2 == "SPS" then
                reg2 = decimalToBinary(19)
            elseif reg2 == "MCB" then
                reg2 = decimalToBinary(20)
            elseif reg2 == "MCL" then
                reg2 = decimalToBinary(21)
            elseif reg2 == "MDB" then
                reg2 = decimalToBinary(22)
            elseif reg2 == "MDL" then
                reg2 = decimalToBinary(23)
            else
                local registerNumber = tonumber((reg2:gsub("r", "")))
                if not registerNumber or registerNumber < 0 or registerNumber > 15 then
                    error("unknown register: " .. reg2)
                end
                reg2 = decimalToBinary(registerNumber)
            end
            output = output .. "00000100" .. reg1 .. reg2 .. "0000000000000000000000000000000000000000"
        elseif inst == "SYS" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output.."00000101"..decimalToBinary32(target / 8).."000000000000000000000000"
        elseif inst == "JMP" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output .. "00000110" .. decimalToBinary32(target / 8) .. "000000000000000000000000"

        elseif inst == "CMP" then
            local status = 0
            local v1, v2 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*(%S+)")

            if v1:find("r", 1, true) then
                status = 1
            end

            if v2:find("r", 1, true) then
                if status == 1 then
                    status = 3
                else
                    status = 2
                end
            end
            output = output .. "00000111" .. decimalToBinary(tonumber((v1:gsub("r", "")))) .. decimalToBinary(tonumber((v2:gsub("r", "")))) .. decimalToBinary(status) .. "00000000000000000000000000000000"
        elseif inst == "JZ" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output .. "00001000" .. decimalToBinary32(target / 8) .. "000000000000000000000000"

        elseif inst == "JZF" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output .. "00001001" .. decimalToBinary32(target / 8) .. "000000000000000000000000"

        elseif inst == "JN" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output .. "00001010" .. decimalToBinary32(target / 8) .. "000000000000000000000000"

        elseif inst == "JNF" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output .. "00001011" .. decimalToBinary32(target / 8) .. "000000000000000000000000"

        elseif inst == "CALL" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local target = resolveLabel(label)
            output = output .. "00001100" .. decimalToBinary32(target / 8) .. "000000000000000000000000"

        elseif inst == "RET" then
            output = output .. "0000110100000000000000000000000000000000000000000000000000000000"
        elseif inst == "MREAD" then
            local status = 1
            local v1, reg1 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*")
            if v1:match("^io%d+$") then
                local index = tonumber(v1:match("^io(%d+)$"))
                v1 = tostring(100000 + index)
            end
            if v1:match("^d%d+$") then
                local index = tonumber(v1:match("^d(%d+)$"))
                v1 = tostring(1000000 + index)
            end
            if v1:match("^f%d+$") then
                local index = tonumber(v1:match("^f(%d+)$"))
                v1 = tostring(10000000 + index)
            end
            if v1:find("r", 1, true) then
                v1 = decimalToBinary32(tonumber((v1:gsub("r", ""))))
                status = 2
            else
                v1 = decimalToBinary32(tonumber(v1))
            end
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            output = output.."00001110"..v1..reg1..decimalToBinary(status).."00000000"
        elseif inst == "MLOAD" then
            local status = 0
            local v1, v2 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*(%S+)")

            if v1:match("^io%d+$") then
                local index = tonumber(v1:match("^io(%d+)$"))
                v1 = tostring(100000 + index)
            end

            if v1:match("^d%d+$") then
                local index = tonumber(v1:match("^d(%d+)$"))
                v1 = tostring(1000000 + index)
            end

            if v1:match("^f%d+$") then
                local index = tonumber(v1:match("^f(%d+)$"))
                v1 = tostring(10000000 + index)
            end

            if v1:find("r", 1, true) then
                status = 1
            end

            if v2:find("r", 1, true) then
                if status == 1 then
                    status = 3
                else
                    status = 2
                end
            end

            output = output.."00001111"..decimalToBinary32(tonumber((v1:gsub("r", ""))))..decimalToBinary(tonumber((v2:gsub("r", ""))))..decimalToBinary(status).."00000000"
        elseif inst == "MPULL" then
            local status = 0
            local v1, v2, v3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")

            if v3:find("r", 1, true) then
                status = 1
            end

            output = output.."00011101"..decimalToBinary16(tonumber((v1:gsub("r", ""))))..decimalToBinary16(tonumber((v2:gsub("r", ""))))..decimalToBinary(tonumber((v3:gsub("r", ""))))..decimalToBinary(status).."00000000"
        elseif inst == "POP" then
            local reg1 = string.match(current, "^%S+%s+([^,%s]+)")
            reg1 = reg1:gsub("r", "")
            reg1 = decimalToBinary(tonumber(reg1))
            output = output.."00010000"..reg1.."000000000000000000000000000000000000000000000000"
        elseif inst == "PUSH" then
            local reg1 = string.match(current, "^%S+%s+([^,%s]+)")
            reg1 = reg1:gsub("r", "")
            reg1 = decimalToBinary(tonumber(reg1))
            output = output.."00010001"..reg1.."000000000000000000000000000000000000000000000000"
        elseif inst == "AND" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output .."00010010"..reg1..reg2..reg3.."00000000000000000000000000000000"
        elseif inst == "NOT" then
            local reg1 = string.match(current, "^%S+%s+([^,%s]+)")
            reg1 = reg1:gsub("r", "")
            reg1 = decimalToBinary(tonumber(reg1))
            output = output.."00010011"..reg1.."000000000000000000000000000000000000000000000000"
        elseif inst == "OR" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output.."00010100"..reg1..reg2..reg3.."00000000000000000000000000000000"
        elseif inst == "XOR" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output.."00010101"..reg1..reg2..reg3.."00000000000000000000000000000000"
        elseif inst == "INC" then
            local reg1 = string.match(current, "^%S+%s+([^,%s]+)")
            reg1 = reg1:gsub("r", "")
            reg1 = decimalToBinary(tonumber(reg1))
            output = output.."00010110"..reg1.."000000000000000000000000000000000000000000000000"
        elseif inst == "DEC" then
            local reg1 = string.match(current, "^%S+%s+([^,%s]+)")
            reg1 = reg1:gsub("r", "")
            reg1 = decimalToBinary(tonumber(reg1))
            output = output.."00010111"..reg1.."000000000000000000000000000000000000000000000000"
        elseif inst == "MUL" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output.."00011000"..reg1..reg2..reg3.."00000000000000000000000000000000"
        elseif inst == "DIV" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output.."00011001"..reg1..reg2..reg3.."00000000000000000000000000000000"
        elseif inst == "MOD" then
            local reg1, reg2, reg3 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            reg1 = decimalToBinary(tonumber((reg1:gsub("r", ""))))
            reg2 = decimalToBinary(tonumber((reg2:gsub("r", ""))))
            reg3 = decimalToBinary(tonumber((reg3:gsub("r", ""))))
            output = output.."00011010"..reg1..reg2..reg3.."00000000000000000000000000000000"
        elseif inst == "SEL" then
            local status = 0
            local reg1, v1, v2 = string.match(current,"^%S+%s+([^,%s]+)%s*,%s*([^,%s]+)%s*,%s*(%S+)")
            if v1:match("^r%d+$") then status = 1 end
            if v2:match("^r%d+$") then
                if status == 1 then
                    status = 3
                else
                    status = 2
                end
            end
            reg1 = decimalToBinary(tonumber((reg1:gsub("^r", ""))))
            v1 = decimalToBinary32(tonumber((v1:gsub("^r", ""))))
            v2 = decimalToBinary(tonumber((v2:gsub("^r", ""))))
            output = output ..decimalToBinary(31).. reg1.. v1.. v2.. decimalToBinary(status)
        elseif inst == "MREAD32" then
            local status = 1
            local v1, reg1 = string.match(current,"^%S+%s+([^,%s]+)%s*,%s*([rR]?%d+)%s*$")
            if v1:match("^io%d+$") then
                local index = tonumber(v1:match("^io(%d+)$"))
                v1 = tostring(100000 + index)
            end
            if v1:match("^d%d+$") then
                local index = tonumber(v1:match("^d(%d+)$"))
                v1 = tostring(1000000 + index)
            end
            if v1:match("^f%d+$") then
                local index = tonumber(v1:match("^f(%d+)$"))
                v1 = tostring(10000000 + index)
            end
            if v1:match("^r%d+$") then
                v1 = decimalToBinary32(tonumber(v1:sub(2)))
                status = 2
            else
                v1 = decimalToBinary32(tonumber(v1))
            end
            local regNumber = tonumber((reg1:gsub("^[rR]", "")))
            reg1 = decimalToBinary(regNumber)
            output = output.."00011100"..v1..reg1..decimalToBinary(status).."00000000"
        elseif inst == "MLOAD32" then
            local status = 2
            local v1, v2 = string.match(current, "^%S+%s+([^,%s]+)%s*,%s*(%S+)")
            if v1:match("^io%d+$") then
                local index = tonumber(v1:match("^io(%d+)$"))
                v1 = tostring(100000 + index)
            end
            if v1:match("^d%d+$") then
                local index = tonumber(v1:match("^d(%d+)$"))
                v1 = tostring(1000000 + index)
            end
            if v1:match("^f%d+$") then
                local index = tonumber(v1:match("^f(%d+)$"))
                v1 = tostring(10000000 + index)
            end
            if v1:match("^r%d+$") then
                status = 3
            end
            local address = tonumber((v1:gsub("^r", "")))
            local sourceReg = tonumber((v2:gsub("^r", "")))
            output = output.."00011011"..decimalToBinary32(address)..decimalToBinary(sourceReg)..decimalToBinary(status).."00000000"
        elseif inst == "IRET" then
            local label = string.match(current, "^%S+%s+(%S+)")
            local status = 0
            local target = 0

            if label then
                if label:match("^r%d+$") then
                    target = tonumber(label:sub(2))
                    status = 2
                else
                    target = resolveLabel(label) / 8
                    status = 1
                end
            end

            output = output..decimalToBinary(32)..decimalToBinary32(target)..decimalToBinary(status).."0000000000000000"
        elseif inst == "END" then
            output = output .. "1111111100000000000000000000000000000000000000000000000000000000"
        else
            local targetLabel = aliases[inst]
            if targetLabel then
                local target = resolveLabel(targetLabel)
                output = output.. "00001100".. decimalToBinary32(target / 8).. "000000000000000000000000"
            else
                error("there is no instruction or alias of: " .. inst)
            end
        end
        local instructionLength = #output - before

        if instructionLength ~= 64 then
            error("instruction length invalid " .. current .. " made " .. instructionLength .. " bits instead of 64")
        end
    end

    for name, target in pairs(syslabels) do
        labels[name] = target
        labels["SYS_" .. name] = target
    end

    globalFaultAdr = syslabels["FAULT"]
    globalLabels = labels

    return output, startAdr, globalFaultAdr
end
