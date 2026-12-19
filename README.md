# CrinuxLive-Virtual-CPU
A entire virtual computer with a CPU and RAM written in Lua using the AWESOME framework Love2D. NO AI!
Currently main.lua includes the assembler, and the CPU + memory. Next update will include a working version of a compiler for a low-level lanquage -> CASM. Eventually, once all 3 are done, they will be split into indiviual repos as I begin on my OS (that will be written in that low level lanquage).
main.casm is a template file in CASM for the Fibonacci sequence.
Currently the ISA supports:

- MOV r1, 67 (set a register to a integer or a label)
- CPY r2, r1 (set a register to a register)
- START: (a label used for jumping and later functions. CPU runs START: label to run the program, starting code must be inside that.)
- SYS_CALL: (a label used for system calls)
- JMP START (jump up a label)
- END (ends execution, also auto-ends at the end of a file)
- ADD r3,r1,r2 (adds registers. in this case it adds r1 and r2 and outputs into r3)
- SUB r3,r1,r2 (subs registers. in this case it subs r1 and r2 and outputs into r3)
- SYS CALL (CALL but for system calls, and the door from APP back into KERNEL)
- IRET (KERNEL only. go back to the app that called SYS, or IRET START to throw it away and start a new one)
- CMP r1,0 (compares 2 integers or registers. value 1 - value 2 = output, if output is zero set zero flag, if negative raise negative flag)
- JZ START (jump to a label IF zero flag is raised)
- JZF START (jump to a label IF zero flag is NOT raised)
- JN START (jump to a label IF negative flag is raised)
- JNF START (jump to a label IF negative flag is NOT raised)
- CALL START (jmp, but treats it as a function and sets return adr)
- RET (return from a function, set program counter to return adr + 1)
- MLOAD r1,r2 (load a value (second argument) into a memory address (first argument))
- MREAD r1,r2 (read a address (first argument) and put it into a register (r2))
- Both MLOAD and MREAD support integers or registers for every argument except the second one on MREAD
- MPULL 1000,2000,8 (moves that many bytes from the first address to the second address. the third argument is a integer or a register. KERNEL only, a APP program doing it gets ignored)
- POP r1 (Pops the top entry off the stack and moves it into r1)
- PUSH r1 (Pushes the data of r1 onto the stack)
- AND r1,r2,r3 (Bitwise operation, r2 AND r3 = r1)
- OR r1,r2,r3 (Bitwise operation, r2 OR r3 = r1)
- XOR r1,r2,r3 (Bitwise operation, r2 XOR r3 = r1)
- NOT r1 (Bitwise operation, r1 = NOT r1)
- INC r1 (adds 1 to a register)
- DEC r1 (takes 1 off a register)
- MUL r3,r1,r2 (multiplies r1 by r2 and outputs into r3)
- DIV r3,r1,r2 (divides r1 by r2 and outputs into r3. whole numbers only and it errors if r2 is 0)
- MOD r3,r1,r2 (remainder of r1 / r2. same rules as DIV)
- MLOAD32 r1,r2 (writes a full 32 bit register into 4 bytes of memory, starting at the first argument)
- MREAD32 r1,r2 (reads 4 bytes starting at the first argument and puts the 32 bit value into r2)
- SEL r1,r2,3 (pulls one digit out of a number and puts it into r1. the third argument is which digit, counted from the right)

There are 24 registers that support 32 bit integers, r0 to r23. r17, r18 and r19 also go by SOX, SOY and SPS. SOX and SOY shift the stamp around the screen and SPS is how many screen pixels one drawn pixel takes up. r20, r21, r22 and r23 also go by MCB, MCL, MDB and MDL. the rest are yours to use.

The CPU has two modes, KERNEL and APP, and it boots in KERNEL. only a KERNEL program can write MCB, MCL, MDB and MDL, MPULL, PUSH or POP, a APP program that tries any of them gets ignored.

MCB is the first byte of code a APP program may run and MCL is the first byte after it, so it runs from MCB to MCL - 1. MDB is the first byte of memory it may touch and MDL is how many bytes it gets, so it reaches MDB to MDB + MDL - 1. io and the display sit outside that window and are always reachable, the rest of memory is not. a APP program that touches memory outside its window, jumps out of its code window or writes over its own code faults. a fault puts the fault number in r0 and jumps to the SYS_FAULT: label with KERNEL running again. 1 is a bad write, 2 is a bad read, 3 is a bad jump and 4 is END. with no SYS_FAULT: label the CPU errors the way it used to.

A APP program's code addresses are relative to MCB. JMP, JZ, JZF, JN, JNF and CALL all count from the first byte of the app, and MOV r1, LABEL gives a app relative address too, so a image can be loaded anywhere and still run. SYS is the only one that stays absolute, because it points at the kernel.

SYS is the door between the two modes. a APP program runs SYS PRINT and the CPU saves everything it is doing, puts KERNEL back on and jumps to SYS_PRINT:. the kernel answers with IRET and the CPU puts the app back exactly where it left off. r0 carries whatever the kernel left in it, r1 to r19 come back the way they were, and MCB, MCL, MDB and MDL stay whatever the kernel set them to. IRET START instead throws the running app away and starts a new one at START with a empty register file.

Memory is byte addressed and there is 65536 bytes of it. byte 1 holds how many instructions got loaded, code starts at byte 2 and runs from the START: label. the stack starts at 65535 and grows down, so keep your data low or the stack will run into it.

The IO range starts at 100000, which is io0. you write a byte there, the emulator does the thing and clears it again, so it works like a command port. the IO window runs from 100000 to 100999, the display block sits on its own at 1000000 and the file block sits at 10000000.

Printing, io0 to io10:
- io0 (100000) prints a number onto the line you are on
- io1 (100001) prints one character onto the line you are on
- io2 (100002) starts a new line
- io3 (100003) prints everything you built up and then clears it
- io4 (100004) prints one character straight away with no new line. this is the one to use if you want the screen to update while someone types
- io5 (100005) backspace. takes the last character off the line and rubs it off the screen. does nothing if the line is already empty
- io6 (100006) rubs the last character off the screen without touching the line, for text that already got printed
- io7 (100007) wipes the last printed line off the screen
- io8 (100008) new line straight away, nothing buffered
- io9 and io10 (100009, 100010) spare

Keyboard, io11 to io69. it works like a real keyboard, keys land in a queue and you read them out one at a time. the queue holds 16.
- io11 (100011) the last key pressed, as a byte. shift is already applied so it is the exact byte io1 and io4 want
- io12 (100012) how many keys are waiting
- io13 (100013) the oldest key waiting
- io14 (100014) write 1 to take that oldest key out
- io15 to io18 (100015 - 100018) up, down, left, right. 1 while held
- io19 (100019) 1 if any key at all is held
- io20 (100020) space
- io21 (100021) shift
- io22 (100022) enter
- io23 (100023) backspace
- io24 (100024) escape
- io25 (100025) tab
- io26 (100026) ctrl
- io27 (100027) alt
- io28 to io31 (100028 - 100031) the clock in milliseconds, 32 bit
- io32 (100032) how many keys fit in the queue, 16
- io33 (100033) how many keys got dropped because the queue was full. write 0 to clear it
- io34 to io59 (100034 - 100059) a to z. 1 while held
- io60 to io69 (100060 - 100069) 0 to 9. 1 while held

Display, d0 to d11 at 1000000. this is the pixel side. you build a stamp (a pile of pixels), then push the stamp onto the screen.
- d0 (1000000) push the whole stamp onto the screen at the SOX and SOY offset
- d1 (1000001) take the last push back off the screen
- d2 (1000002) clear the screen
- d3 (1000003) x of the pixel you are about to add
- d4 (1000004) y of that pixel
- d5 to d8 (1000005 - 1000008) red, green, blue, alpha. 0 to 255
- d9 (1000009) add that pixel to the stamp
- d10 (1000010) take the last pixel off the stamp
- d11 (1000011) empty the stamp

File, f0 onwards at 10000000. this is a live copy of one file at a time.
- loadFile loads a file into the block. only one is loaded at a time and loading another one replaces it
- f0 (10000000) the first byte of the file, f1 the second, f2 the third and so on. a 3 byte file gives you f0, f1 and f2
- reading f2 gives you the byte of that letter or number, so MREAD f2, r1 then MLOAD io1, r1 prints it
- writing to f2 writes that byte back into the file, so the block and the file stay the same thing
- anything past the end of the file reads as 0

Also it uses the GNU General Public License to generally license the public

