# H-bridge serial protocol for the Arduino Nano controller.
# See ../hbridge/hbridge.ino for the firmware side.
# Copied from ../hbridge/hbridge_controller.jl and adapted as a module submodule.

using LibSerialPort

const FRAME_START = 0xAA
const CMD_SET_DUTY  = 0x01
const CMD_SET_FREQ  = 0x02
const CMD_GET_STATUS = 0x03

const STATUS_OK = 0x00

"""Compute CCITT-FALSE CRC16 over a byte vector."""
function crc16_ccitt(data::Vector{UInt8})::UInt16
    crc = 0xFFFF
    for b in data
        crc ⊻= UInt16(b) << 8
        for _ in 1:8
            if (crc & 0x8000) != 0
                crc = (crc << 1) ⊻ 0x1021
            else
                crc <<= 1
            end
        end
    end
    return crc
end

"""Build a binary frame: [0xAA] [LEN] [CMD] [PAYLOAD...] [CRC16-LE]."""
function build_frame(cmd::UInt8, payload::Vector{UInt8})::Vector{UInt8}
    len = UInt8(1 + length(payload))
    data = vcat(UInt8[len, cmd], payload)
    crc = crc16_ccitt(data)
    return vcat(UInt8[FRAME_START], data, UInt8[crc & 0xFF, (crc >> 8) & 0xFF])
end

"""Read up to n bytes from the serial port, returning what was read before timeout."""
function read_bytes(sp, n::Int; timeout_s::Real=0.5)::Vector{UInt8}
    set_read_timeout(sp, timeout_s)
    buf = UInt8[]
    while length(buf) < n
        try
            chunk = read(sp, n - length(buf))
            append!(buf, chunk)
            if length(chunk) == 0
                break
            end
        catch e
            if isa(e, LibSerialPort.Timeout)
                break
            else
                rethrow(e)
            end
        end
    end
    return buf
end

"""Try to read and parse one response frame. Returns (cmd, payload) or nothing."""
function read_response(sp; timeout_s::Real=0.5)::Union{Tuple{UInt8,Vector{UInt8}},Nothing}
    set_read_timeout(sp, timeout_s)

    buf = read_bytes(sp, 1, timeout_s=timeout_s)
    length(buf) < 1 || buf[1] != FRAME_START && return nothing

    buf = read_bytes(sp, 1, timeout_s=timeout_s)
    length(buf) < 1 && return nothing
    len = buf[1]
    len == 0 && return nothing

    buf = read_bytes(sp, len + 2, timeout_s=timeout_s)
    length(buf) < len + 2 && return nothing

    data = buf[1:len]
    crc_received = UInt16(buf[len+1]) | (UInt16(buf[len+2]) << 8)
    crc_calc = crc16_ccitt(vcat(UInt8[len], data))
    crc_received != crc_calc && return nothing

    return data[1], data[2:end]
end

"""Send a command and wait for a valid response, with retries."""
function send_command(sp, cmd::UInt8, payload::Vector{UInt8};
                      timeout_s::Real=0.5, retries::Int=3)
    frame = build_frame(cmd, payload)
    for attempt in 1:retries
        sp_flush(sp, SP_BUF_BOTH)
        write(sp, frame)
        resp = read_response(sp, timeout_s=timeout_s)
        if isnothing(resp)
            @warn "Bad or missing response on attempt $attempt"
            continue
        end
        return resp
    end
    error("No valid response after $retries attempts")
end

"""Open the serial port at 115200 baud."""
function open_port(port_name::String; baudrate::Int=115200)
    sp = LibSerialPort.open(port_name, baudrate)
    set_flow_control(sp)
    sp_flush(sp, SP_BUF_BOTH)
    sleep(2.0)
    sp_flush(sp, SP_BUF_BOTH)
    return sp
end

"""Close an open serial port."""
function close_port(sp)
    close(sp)
end

"""Set H-bridge output percentage (-100..100). Returns the acknowledged value."""
function set_duty(sp, percent::Int)::Int
    percent = clamp(percent, -100, 100)
    _, payload = send_command(sp, CMD_SET_DUTY, UInt8[reinterpret(UInt8, Int8(percent))])
    length(payload) != 2 && error("Unexpected duty response length: $(length(payload))")
    status = payload[2]
    status != STATUS_OK && error("Set duty failed (status 0x$(string(status, base=16)))")
    return Int(reinterpret(Int8, payload[1]))
end

"""Set PWM carrier frequency in Hz. Returns the actual frequency achieved."""
function set_freq(sp, freq_hz::Int)::Int
    freq_hz = max(freq_hz, 1)
    _, payload = send_command(sp, CMD_SET_FREQ,
                              UInt8[freq_hz & 0xFF, (freq_hz >> 8) & 0xFF])
    length(payload) != 3 && error("Unexpected frequency response length: $(length(payload))")
    status = payload[3]
    status != STATUS_OK && error("Set frequency failed (status 0x$(string(status, base=16)))")
    actual = Int(UInt16(payload[1]) | (UInt16(payload[2]) << 8))
    return actual
end

"""Read current status from the Nano."""
function get_status(sp)
    _, payload = send_command(sp, CMD_GET_STATUS, UInt8[])
    length(payload) != 5 && error("Unexpected status response length: $(length(payload))")
    percent = Int(reinterpret(Int8, payload[1]))
    freq = Int(UInt16(payload[2]) | (UInt16(payload[3]) << 8))
    top = Int(UInt16(payload[4]) | (UInt16(payload[5]) << 8))
    return (percent=percent, freq=freq, top=top)
end
