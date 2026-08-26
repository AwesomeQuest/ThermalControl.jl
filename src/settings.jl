# Session settings persistence via ImGui's .ini settings handler.

function default_calibration_path()
    # Calibration is now stored directly in the session settings, not an external file.
    return ""
end

mutable struct SessionSettings
    camera_dev::String
    arduino_port::String
    cal_path::String
    setpoint::Float64
    Kp::Float64
    Ki::Float64
    Kd::Float64
    reverse_polarity::Bool
    deadband::Float64
    safety_max_temp::Float64
    cal_offset::Float64
    cal_gain::Float64
    cal_ref_temp::Float64
    cal_raw_mean::Float64
    cal_n_pixels::Int
    cal_timestamp::Int
    cal_loaded::Bool
    cal_ui_ref_temp::Float64
    cal_ui_hot_ref_temp::Float64
    cal_ui_manual_offset::Float64
    cal_ui_manual_gain::Float64
end

const SESSION_SETTINGS = Ref(SessionSettings(
    "/dev/video0",
    "",
    default_calibration_path(),
    25.0,
    10.0,
    0.1,
    0.0,
    false,
    0.05,
    70.0,
    0.0,
    1.0,
    0.0,
    0.0,
    0,
    0,
    false,
    25.0,
    50.0,
    0.0,
    1.0,
))

function sync_state_to_settings!()
    s = SESSION_SETTINGS[]
    s.camera_dev = CAMERA_STATE.dev
    s.arduino_port = ARDUINO_STATE.port
    s.cal_path = CONTROL_STATE.cal_path
    s.setpoint = CONTROL_STATE.setpoint
    s.Kp = CONTROL_STATE.Kp
    s.Ki = CONTROL_STATE.Ki
    s.Kd = CONTROL_STATE.Kd
    s.reverse_polarity = CONTROL_STATE.reverse_polarity
    s.deadband = CONTROL_STATE.deadband
    s.safety_max_temp = CONTROL_STATE.safety_max_temp
    if CAMERA_STATE.cal !== nothing
        cal = CAMERA_STATE.cal
        s.cal_offset = cal.offset_c
        s.cal_gain = cal.gain
        s.cal_ref_temp = cal.reference_temp_c
        s.cal_raw_mean = cal.lepton_raw_mean_c
        s.cal_n_pixels = cal.n_pixels
        s.cal_timestamp = cal.timestamp_unix
        s.cal_loaded = true
    else
        s.cal_loaded = false
    end
    s.cal_ui_ref_temp = CONTROL_STATE.cal_ref_temp
    s.cal_ui_hot_ref_temp = CONTROL_STATE.cal_hot_ref_temp
    s.cal_ui_manual_offset = CONTROL_STATE.cal_manual_offset
    s.cal_ui_manual_gain = CONTROL_STATE.cal_manual_gain
end

function sync_settings_to_state!()
    s = SESSION_SETTINGS[]
    CAMERA_STATE.dev = s.camera_dev
    ARDUINO_STATE.port = s.arduino_port
    CONTROL_STATE.cal_path = s.cal_path
    CONTROL_STATE.setpoint = s.setpoint
    CONTROL_STATE.Kp = s.Kp
    CONTROL_STATE.Ki = s.Ki
    CONTROL_STATE.Kd = s.Kd
    CONTROL_STATE.reverse_polarity = s.reverse_polarity
    CONTROL_STATE.deadband = s.deadband
    CONTROL_STATE.safety_max_temp = s.safety_max_temp
    CONTROL_STATE.cal_ref_temp = s.cal_ui_ref_temp
    CONTROL_STATE.cal_hot_ref_temp = s.cal_ui_hot_ref_temp
    if s.cal_loaded
        CAMERA_STATE.cal = Lepton2.Calibration(
            s.cal_offset, s.cal_gain, s.cal_ref_temp,
            s.cal_raw_mean, s.cal_n_pixels, s.cal_timestamp)
        # When a calibration is present, the manual fields track it.
        CONTROL_STATE.cal_manual_offset = s.cal_offset
        CONTROL_STATE.cal_manual_gain = s.cal_gain
    else
        CAMERA_STATE.cal = nothing
        CONTROL_STATE.cal_manual_offset = s.cal_ui_manual_offset
        CONTROL_STATE.cal_manual_gain = s.cal_ui_manual_gain
    end
    # Keep the calibration text buffer in sync.
    fill!(CONTROL_STATE.cal_path_buf, 0)
    bytes = Vector{UInt8}(CONTROL_STATE.cal_path)
    len = min(length(bytes), length(CONTROL_STATE.cal_path_buf) - 1)
    copyto!(CONTROL_STATE.cal_path_buf, 1, bytes, 1, len)
end

function settings_read_open(ctx, handler, name)
    return pointer_from_objref(SESSION_SETTINGS)
end

function settings_read_line(ctx, handler, entry, line)
    s = unsafe_pointer_to_objref(entry)::Ref{SessionSettings}
    l = unsafe_string(line)
    parts = split(l, "=", limit=2)
    length(parts) != 2 && return
    key, value = parts[1], parts[2]
    if key == "camera_dev"
        s[].camera_dev = value
    elseif key == "arduino_port"
        s[].arduino_port = value
    elseif key == "cal_path"
        s[].cal_path = value
    elseif key == "setpoint"
        s[].setpoint = parse(Float64, value)
    elseif key == "Kp"
        s[].Kp = parse(Float64, value)
    elseif key == "Ki"
        s[].Ki = parse(Float64, value)
    elseif key == "Kd"
        s[].Kd = parse(Float64, value)
    elseif key == "reverse_polarity"
        s[].reverse_polarity = value == "1"
    elseif key == "deadband"
        s[].deadband = parse(Float64, value)
    elseif key == "safety_max_temp"
        s[].safety_max_temp = parse(Float64, value)
    elseif key == "cal_offset"
        s[].cal_offset = parse(Float64, value)
    elseif key == "cal_gain"
        s[].cal_gain = parse(Float64, value)
    elseif key == "cal_ref_temp"
        s[].cal_ref_temp = parse(Float64, value)
    elseif key == "cal_raw_mean"
        s[].cal_raw_mean = parse(Float64, value)
    elseif key == "cal_n_pixels"
        s[].cal_n_pixels = parse(Int, value)
    elseif key == "cal_timestamp"
        s[].cal_timestamp = parse(Int, value)
    elseif key == "cal_loaded"
        s[].cal_loaded = value == "1"
    elseif key == "cal_ui_ref_temp"
        s[].cal_ui_ref_temp = parse(Float64, value)
    elseif key == "cal_ui_hot_ref_temp"
        s[].cal_ui_hot_ref_temp = parse(Float64, value)
    elseif key == "cal_ui_manual_offset"
        s[].cal_ui_manual_offset = parse(Float64, value)
    elseif key == "cal_ui_manual_gain"
        s[].cal_ui_manual_gain = parse(Float64, value)
    end
    return
end

function _escape_pct(s::String)
    return replace(s, "%" => "%%")
end

function settings_write_all(ctx, handler, buf)
    s = SESSION_SETTINGS[]
    ig.Appendf(buf, "[ThermalControl][Settings]\n")
    ig.Appendf(buf, "camera_dev=$(_escape_pct(s.camera_dev))\n")
    ig.Appendf(buf, "arduino_port=$(_escape_pct(s.arduino_port))\n")
    ig.Appendf(buf, "cal_path=$(_escape_pct(s.cal_path))\n")
    ig.Appendf(buf, "setpoint=$(@sprintf("%.6f", s.setpoint))\n")
    ig.Appendf(buf, "Kp=$(@sprintf("%.6f", s.Kp))\n")
    ig.Appendf(buf, "Ki=$(@sprintf("%.6f", s.Ki))\n")
    ig.Appendf(buf, "Kd=$(@sprintf("%.6f", s.Kd))\n")
    ig.Appendf(buf, "reverse_polarity=$(s.reverse_polarity ? 1 : 0)\n")
    ig.Appendf(buf, "deadband=$(@sprintf("%.6f", s.deadband))\n")
    ig.Appendf(buf, "safety_max_temp=$(@sprintf("%.6f", s.safety_max_temp))\n")
    ig.Appendf(buf, "cal_offset=$(@sprintf("%.6f", s.cal_offset))\n")
    ig.Appendf(buf, "cal_gain=$(@sprintf("%.6f", s.cal_gain))\n")
    ig.Appendf(buf, "cal_ref_temp=$(@sprintf("%.6f", s.cal_ref_temp))\n")
    ig.Appendf(buf, "cal_raw_mean=$(@sprintf("%.6f", s.cal_raw_mean))\n")
    ig.Appendf(buf, "cal_n_pixels=$(s.cal_n_pixels)\n")
    ig.Appendf(buf, "cal_timestamp=$(s.cal_timestamp)\n")
    ig.Appendf(buf, "cal_loaded=$(s.cal_loaded ? 1 : 0)\n")
    ig.Appendf(buf, "cal_ui_ref_temp=$(@sprintf("%.6f", s.cal_ui_ref_temp))\n")
    ig.Appendf(buf, "cal_ui_hot_ref_temp=$(@sprintf("%.6f", s.cal_ui_hot_ref_temp))\n")
    ig.Appendf(buf, "cal_ui_manual_offset=$(@sprintf("%.6f", s.cal_ui_manual_offset))\n")
    ig.Appendf(buf, "cal_ui_manual_gain=$(@sprintf("%.6f", s.cal_ui_manual_gain))\n")
    return
end

function install_settings_handler!()
    handler = ig.lib.ImGuiSettingsHandler(
        pointer("ThermalControl"),
        ig.ImHashStr("ThermalControl"),
        C_NULL,  # ClearAllFn
        C_NULL,  # ReadInitFn
        @cfunction(settings_read_open, Ptr{Cvoid},
            (Ptr{ig.lib.ImGuiContext}, Ptr{ig.lib.ImGuiSettingsHandler}, Ptr{Cchar})),
        @cfunction(settings_read_line, Cvoid,
            (Ptr{ig.lib.ImGuiContext}, Ptr{ig.lib.ImGuiSettingsHandler}, Ptr{Cvoid}, Ptr{Cchar})),
        C_NULL,  # ApplyAllFn
        @cfunction(settings_write_all, Cvoid,
            (Ptr{ig.lib.ImGuiContext}, Ptr{ig.lib.ImGuiSettingsHandler}, Ptr{ig.lib.ImGuiTextBuffer})),
        C_NULL   # UserData
    )
    ig.AddSettingsHandler(Ref(handler))
end
