; Instructions that Odin cannot express, and the entry points of interrupts, system calls and cores.
; Win64 ABI: args in RCX, RDX, R8, R9; return in RAX
; https://learn.microsoft.com/en-us/cpp/build/x64-calling-convention#callercallee-saved-registers

bits 64
default rel
section .text

PROGRAM_SS          equ 0x2B
PROGRAM_CS          equ 0x33
CORE_PROGRAM_STACK  equ 16 ; in Core
CORE_KERNEL_STACK   equ 84

global arch_inb
arch_inb:
    mov dx, cx
    xor eax, eax
    in al, dx
    ret

global arch_outb
arch_outb:
    mov ax, dx
    mov dx, cx
    out dx, al
    ret

global arch_inw
arch_inw:
    mov dx, cx
    xor eax, eax
    in ax, dx
    ret

global arch_outw
arch_outw:
    mov ax, dx
    mov dx, cx
    out dx, ax
    ret

global arch_inl
arch_inl:
    mov dx, cx
    in eax, dx
    ret

; PCI Express configuration space. AMD processors require eax as the data register, which a
; compiler does not promise. https://github.com/torvalds/linux/blob/v6.12/arch/x86/include/asm/pci_x86.h
global arch_config_read32
arch_config_read32:
    mov eax, [rcx]
    ret

global arch_config_write32
arch_config_write32:
    mov eax, edx
    mov [rcx], eax
    ret

global arch_cli
arch_cli:
    cli
    ret

global arch_sti
arch_sti:
    sti
    ret

global arch_rdtsc
arch_rdtsc:
    rdtsc
    shl rdx, 32
    or rax, rdx
    ret

global arch_read_cr2
arch_read_cr2:
    mov rax, cr2
    ret

global arch_read_cr0
arch_read_cr0:
    mov rax, cr0
    ret

global arch_write_cr0
arch_write_cr0:
    mov cr0, rcx
    ret

global arch_write_cr3
arch_write_cr3:
    mov cr3, rcx
    ret

global arch_read_cr4
arch_read_cr4:
    mov rax, cr4
    ret

global arch_write_cr4
arch_write_cr4:
    mov cr4, rcx
    ret

global arch_rdmsr
arch_rdmsr:
    rdmsr
    shl rdx, 32
    or rax, rdx
    ret

global arch_wrmsr
arch_wrmsr:
    mov rax, rdx
    shr rdx, 32
    wrmsr
    ret

global arch_invlpg
arch_invlpg:
    invlpg [rcx]
    ret

; Zeroes rdx bytes at rcx, a multiple of 8, 8 at a time, which processors turn into whole cache lines
global arch_zero
arch_zero:
    push rdi
    mov rdi, rcx
    mov rcx, rdx
    shr rcx, 3
    xor eax, eax
    rep stosq
    pop rdi
    ret

; Copies r8 bytes from rdx to rcx, which do not overlap: 8 at a time, and then what is left
global arch_bytes_move
arch_bytes_move:
    push rdi
    push rsi
    mov rdi, rcx
    mov rsi, rdx
    mov rcx, r8
    shr rcx, 3
    rep movsq
    mov ecx, r8d
    and ecx, 7
    rep movsb
    pop rsi
    pop rdi
    ret

global arch_wbinvd
arch_wbinvd:
    wbinvd
    ret

; Writes eax, ebx, ecx and edx to the array in r8
global arch_cpuid
arch_cpuid:
    push rbx
    mov eax, ecx
    mov ecx, edx
    cpuid
    mov [r8], eax
    mov [r8 + 4], ebx
    mov [r8 + 8], ecx
    mov [r8 + 12], edx
    pop rbx
    ret

; Leaves the current stack for good and calls rdx on the one that ends at rcx
global arch_stack_switch
arch_stack_switch:
    mov rsp, rcx
    xor ebp, ebp
    sub rsp, 32
    call rdx
    ud2

; Switches stacks: pushes the callee-saved registers and the x87 and SSE state, stores rsp at rcx, then
; restores the same from the stack in rdx. No program sees the registers of another.
global arch_stack_exchange
arch_stack_exchange:
    push rbx
    push rbp
    push rdi
    push rsi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 512 + 8
    fxsave64 [rsp]
    mov [rcx], rsp
    mov rsp, rdx
    fxrstor64 [rsp]
    add rsp, 512 + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rsi
    pop rdi
    pop rbp
    pop rbx
    ret

; Where stack_exchange returns to on a new stack: calls the procedure in rbx
global arch_stack_begin
arch_stack_begin:
    sub rsp, 32
    call rbx
    ud2

global arch_load_tr
arch_load_tr:
    ltr cx
    ret

global arch_load_gdt
arch_load_gdt:
    lgdt [rcx]

    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax

    push qword 0x08
    lea rax, [rel .reload_cs]
    push rax
    retfq
.reload_cs:
    ret

global arch_load_idt
arch_load_idt:
    lidt [rcx]
    ret

; One stub per vector. Those without an error code push 0, so every frame has the same shape.
; [spec:amd64-apm#p709] (vol. 2, 8.2) (which vectors have one) and [spec:amd64-apm#p746] (vol. 2, 8.9.3)
align 16
isr_stubs:
%assign vector 0
%rep 256
align 16
%if vector != 8 && (vector < 10 || vector > 14) && vector != 17 && vector != 21 && vector != 29 && vector != 30
    push qword 0
%endif
    push qword vector
    jmp isr_common
%assign vector vector + 1
%endrep

isr_common:
    ; A program controls GS and AC, and AC would let the kernel touch user pages
    test byte [rsp + 24], 3 ; CS
    jz .from_kernel
    swapgs
.from_kernel:
    clac
    push r15
    push r14
    push r13
    push r12
    push r11
    push r10
    push r9
    push r8
    push rbp
    push rdi
    push rsi
    push rdx
    push rcx
    push rbx
    push rax

    cld
    mov rcx, rsp
    mov rbx, rsp
    and rsp, -16
    ; The handlers may clobber the volatile SSE registers
    sub rsp, 32 + 6 * 16
%assign i 0
%rep 6
    movaps [rsp + 32 + i * 16], xmm %+ i
%assign i i + 1
%endrep
    extern exception_handler
    extern interrupt_handler
    lea rax, [rel exception_handler]
    lea rdx, [rel interrupt_handler]
    cmp qword [rbx + 15 * 8], 32 ; the vector
    cmovae rax, rdx
    call rax
%assign i 0
%rep 6
    movaps xmm %+ i, [rsp + 32 + i * 16]
%assign i i + 1
%endrep
    mov rsp, rbx

    pop rax
    pop rbx
    pop rcx
    pop rdx
    pop rsi
    pop rdi
    pop rbp
    pop r8
    pop r9
    pop r10
    pop r11
    pop r12
    pop r13
    pop r14
    pop r15
    add rsp, 16
    test byte [rsp + 8], 3
    jz .to_kernel
    swapgs
.to_kernel:
    iretq

; Enters a program at rcx, on the stack rdx, with r8 as its argument. Clears every other register, so
; that nothing of the kernel leaks
global arch_program_enter
arch_program_enter:
    cli
    push qword PROGRAM_SS
    push rdx
    push qword 0x202 ; interrupts on
    push qword PROGRAM_CS
    push rcx
    mov rcx, r8
    xor eax, eax
    xor ebx, ebx
    xor edx, edx
    xor esi, esi
    xor edi, edi
    xor ebp, ebp
%assign i 8
%rep 8
    xor r %+ i, r %+ i
%assign i i + 1
%endrep
%assign i 0
%rep 16
    xorps xmm %+ i, xmm %+ i
%assign i i + 1
%endrep
    fninit
    swapgs
    iretq

; Where SYSCALL arrives, with interrupts off: the number in eax, up to three arguments in r10, rdx and r8.
; The stack is still the program's. Returns the result in rax and zeroes the other volatile registers.
; [spec:amd64-apm#p638] (vol. 2, 6.1.1)
global arch_syscall_entry
arch_syscall_entry:
    swapgs
    mov [gs:CORE_PROGRAM_STACK], rsp
    mov rsp, [gs:CORE_KERNEL_STACK]
    push qword [gs:CORE_PROGRAM_STACK]
    push r11 ; RFLAGS
    push rcx ; RIP
    sub rsp, 40
    mov r9, r8
    mov r8, rdx
    mov rdx, r10
    mov ecx, eax
    extern syscall_handler
    call syscall_handler
    add rsp, 40
    pop rcx
    pop r11
    xor edx, edx
    xor r8, r8
    xor r9, r9
    xor r10, r10
%assign i 0
%rep 6
    xorps xmm %+ i, xmm %+ i
%assign i i + 1
%endrep
    pop rsp
    swapgs
    o64 sysret

global arch_get_isr_stub
arch_get_isr_stub:
    lea rax, [rel isr_stubs]
    shl rcx, 4
    add rax, rcx
    ret

; Interrupts stay off until hlt has begun, so none can slip in between and leave us asleep
global arch_sti_hlt
arch_sti_hlt:
    sti
    hlt
    ret

global arch_hlt
arch_hlt:
    hlt
    ret

global arch_pause
arch_pause:
    pause
    ret

global arch_mfence
arch_mfence:
    mfence
    ret

; Makes earlier stores visible before a WRMSR to the x2APIC, which does not serialize. MFENCE alone is
; enough on AMD ([spec:amd64-apm#p1153] (vol. 2, 16.11.2)), but not on Intel ([spec:intel-sdm#p3611] (vol. 3, 13.12.3))
global arch_msr_fence
arch_msr_fence:
    mfence
    lfence
    ret

global arch_poweroff
arch_poweroff:
    ; QEMU / OVMF ACPI S5 poweroff across PIIX4 (0x404), Q35 (0x604), and Bochs (0xB004)
    mov ax, 0x2000
    mov dx, 0x604
    out dx, ax
    mov dx, 0x404
    out dx, ax
    mov dx, 0xB004
    out dx, ax
    ret

; The current core. Only reliable while interrupts are off
global arch_core
arch_core:
    mov rax, [gs:0]
    ret

; Turns interrupts off and returns whether they were on
global arch_interrupts_off
arch_interrupts_off:
    pushfq
    pop rax
    cli
    shr eax, 9
    and eax, 1
    ret

global arch_trap
arch_trap:
    ud2

; Startup code of the other cores, copied to a page below 1 MiB. Everything that depends on the address
; is in Start_Data, on the next page. [spec:amd64-apm#p974] (vol. 2, 14.6.1)
bits 16
start_16:
    cli
    cld
    mov ax, cs
    add ax, 0x100
    mov ds, ax
    xor ebx, ebx
    mov bx, ax
    shl ebx, 4
    o32 lgdt [32]
    mov eax, cr0
    or al, 1
    mov cr0, eax
    o32 jmp far [40]
bits 32
start_32:
    mov ax, 0x10
    mov ds, ax
    mov ss, ax
    mov eax, [ebx + 64]
    mov cr4, eax
    mov eax, [ebx + 60]
    mov cr3, eax
    mov ecx, 0xC0000080
    mov eax, [ebx + 68]
    xor edx, edx
    wrmsr
    mov eax, [ebx + 56]
    mov cr0, eax
    jmp far [ebx + 48]
bits 64
start_64:
    mov rsp, [rbx + 72]
    mov rcx, [rbx + 80]
    xor ebp, ebp
    sub rsp, 32
    call [rbx + 88]
    ud2
start_end:

; The address of one of the four labels above
global arch_start_code
arch_start_code:
    lea rax, [rel .labels]
    movsxd rcx, dword [rax + rcx * 4]
    lea rax, [rel start_16]
    add rax, rcx
    ret
align 4
.labels: dd 0, start_32 - start_16, start_64 - start_16, start_end - start_16
