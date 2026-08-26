function commandcenter()
    update_camera_texture()

    if ig.BeginTable("main_layout", 2, ig.ImGuiTableFlags_Resizable | ig.ImGuiTableFlags_BordersInnerV)
        ig.TableSetupColumn("Sidebar", ig.ImGuiTableColumnFlags_WidthFixed, 320 * UI.WINSCALE)
        ig.TableSetupColumn("Feed", ig.ImGuiTableColumnFlags_WidthStretch)
        ig.TableNextRow()

        ig.TableSetColumnIndex(0)
        draw_sidebar()

        ig.TableSetColumnIndex(1)
        draw_feed()

        ig.EndTable()
    end
end

# ───────────────────────────── OpenGL texture helpers ─────────────────────────

function ensure_texture(w::Int, h::Int)
    if UI.tex_id == 0 || UI.tex_size != (w, h)
        if UI.tex_id != 0
            id = Ref{UInt32}(UI.tex_id)
            ModernGL.glDeleteTextures(1, id)
        end
        tex = Ref{UInt32}(0)
        ModernGL.glGenTextures(1, tex)
        UI.tex_id = tex[]
        UI.tex_size = (w, h)
        ModernGL.glBindTexture(ModernGL.GL_TEXTURE_2D, UI.tex_id)
        ModernGL.glTexParameteri(ModernGL.GL_TEXTURE_2D, ModernGL.GL_TEXTURE_MIN_FILTER, ModernGL.GL_LINEAR)
        ModernGL.glTexParameteri(ModernGL.GL_TEXTURE_2D, ModernGL.GL_TEXTURE_MAG_FILTER, ModernGL.GL_LINEAR)
        ModernGL.glTexImage2D(ModernGL.GL_TEXTURE_2D, 0, ModernGL.GL_RGB, w, h, 0,
                              ModernGL.GL_RGB, ModernGL.GL_UNSIGNED_BYTE, C_NULL)
    end
end

function update_camera_texture()
    rgb = nothing
    lock(CAMERA_STATE.lock) do
        rgb = CAMERA_STATE.rgb
    end
    rgb === nothing && return
    h, w = size(rgb, 1), size(rgb, 2)
    ensure_texture(w, h)
    ModernGL.glBindTexture(ModernGL.GL_TEXTURE_2D, UI.tex_id)
    # OpenGL expects row-major RGB; Julia is column-major, so permute to (channel, col, row).
    tex_data = permutedims(rgb, (3, 2, 1))
    ModernGL.glTexSubImage2D(ModernGL.GL_TEXTURE_2D, 0, 0, 0, w, h,
                             ModernGL.GL_RGB, ModernGL.GL_UNSIGNED_BYTE, tex_data)
end

# ───────────────────────────── Sidebar panels ─────────────────────────────────

function draw_sidebar()
    draw_camera_panel()
    draw_arduino_panel()
    draw_control_panel()
    draw_autotune_panel()
    draw_calibration_panel()
    draw_log_panel()
end

function video_devices()
    try
        devs = ["/dev/" * f for f in readdir("/dev") if startswith(f, "video")]
        sort!(devs; by=d -> parse(Int, d[length("/dev/video")+1:end]))
        isempty(devs) && return ["/dev/video0"]
        return devs
    catch
        return ["/dev/video0"]
    end
end

function draw_camera_panel()
    if ig.CollapsingHeader("Camera", ig.lib.ImGuiTreeNodeFlags_DefaultOpen)
        devices = video_devices()
        if !isempty(CAMERA_STATE.dev) && !(CAMERA_STATE.dev in devices)
            push!(devices, CAMERA_STATE.dev)
        end
        if isempty(CAMERA_STATE.dev) && !isempty(devices)
            CAMERA_STATE.dev = devices[1]
        end
        current = findfirst(==(CAMERA_STATE.dev), devices)
        current === nothing && !isempty(devices) && (CAMERA_STATE.dev = devices[1])
        idx_ref = Ref(current === nothing ? Cint(0) : Cint(current - 1))
        if ig.Combo("Device", idx_ref, devices)
            CAMERA_STATE.dev = devices[idx_ref[] + 1]
        end

        if !CAMERA_STATE.running
            if ig.Button("Start camera")
                CAMERA_STATE.task = errormonitor(Threads.@spawn start_camera())
            end
        else
            if ig.Button("Stop camera")
                stop_camera()
            end
            ig.SameLine()
            if ig.Button("Run FFC")
                errormonitor(Threads.@spawn run_ffc_for_camera())
            end
        end

        show_scale_ref = UI.show_scale
        @c ig.Checkbox("Show temperature scale", &show_scale_ref)
        UI.show_scale = show_scale_ref

        ig.TextUnformatted(CAMERA_STATE.running ? "Status: running" : "Status: stopped")
        if !isempty(CAMERA_STATE.error_msg)
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.3, 0.3, 1.0))
            ig.TextUnformatted("Error: $(CAMERA_STATE.error_msg)")
            ig.PopStyleColor()
        end
        if !isempty(CAMERA_STATE.overtemp_msg)
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.2, 0.2, 1.0))
            ig.TextUnformatted(CAMERA_STATE.overtemp_msg)
            ig.PopStyleColor()
        end
    end
end

function serial_ports()
    try
        ports = LibSerialPort.get_port_list()
        isempty(ports) && return [""]
        return ports
    catch
        return [""]
    end
end

function draw_arduino_panel()
    if ig.CollapsingHeader("Arduino / H-bridge", ig.lib.ImGuiTreeNodeFlags_DefaultOpen)
        ports = serial_ports()
        if !isempty(ARDUINO_STATE.port) && !(ARDUINO_STATE.port in ports)
            push!(ports, ARDUINO_STATE.port)
        end
        if isempty(ARDUINO_STATE.port) && !isempty(ports)
            ARDUINO_STATE.port = ports[1]
        end
        current = findfirst(==(ARDUINO_STATE.port), ports)
        current === nothing && !isempty(ports) && (ARDUINO_STATE.port = ports[1])
        idx_ref = Ref(current === nothing ? Cint(0) : Cint(current - 1))
        if ig.Combo("Serial port", idx_ref, ports)
            ARDUINO_STATE.port = ports[idx_ref[] + 1]
        end

        if !ARDUINO_STATE.connected
            if ig.Button("Connect")
                errormonitor(Threads.@spawn connect_arduino())
            end
        else
            if ig.Button("Disconnect")
                disconnect_arduino()
            end
        end

        if ARDUINO_STATE.connected
            ig.SameLine()
            if ig.Button("Get status")
                errormonitor(Threads.@spawn refresh_arduino_status())
            end
        end

        ig.TextUnformatted(ARDUINO_STATE.connected ? "Status: connected" : "Status: disconnected")
        if ARDUINO_STATE.last_status !== nothing
            st = ARDUINO_STATE.last_status
            ig.TextUnformatted("Duty:   $(st.percent)%")
            ig.TextUnformatted("Freq:   $(st.freq) Hz")
            ig.TextUnformatted("PWM top: $(st.top)")
        end
    end
end

function draw_control_panel()
    if ig.CollapsingHeader("Temperature Control", ig.lib.ImGuiTreeNodeFlags_DefaultOpen)
        cal_missing = lock(CAMERA_STATE.lock) do
            CAMERA_STATE.cal === nothing
        end
        if cal_missing
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.3, 0.3, 1.0))
            ig.TextUnformatted("Calibration required — control disabled")
            ig.PopStyleColor()
        end

        was_enabled = CONTROL_STATE.enabled
        enabled_ref = CONTROL_STATE.enabled
        @c ig.Checkbox("Enable control", &enabled_ref)
        if enabled_ref && cal_missing
            enabled_ref = false
            add_log!(LOG_WINDOW, "Control disabled: calibration required")
        end
        CONTROL_STATE.enabled = enabled_ref
        if CONTROL_STATE.enabled && !was_enabled
            start_control_loop()
        end

        setpoint_ref = Ref(Cfloat(CONTROL_STATE.setpoint))
        if ig.InputFloat("Setpoint (C)", setpoint_ref, 0.1, 1.0, "%.2f")
            CONTROL_STATE.setpoint = Float64(setpoint_ref[])
        end

        current = current_control_temperature()
        if current !== nothing
            ig.TextUnformatted("Current @ point: $(@sprintf("%.2f", current)) C")
        else
            ig.TextUnformatted("Current @ point: --")
        end

        if CONTROL_STATE.point !== nothing
            ig.TextUnformatted("Control point: $(CONTROL_STATE.point[1]), $(CONTROL_STATE.point[2])")
        else
            ig.TextUnformatted("Control point: none (click the feed)")
        end

        ig.Separator()
        reverse_ref = CONTROL_STATE.reverse_polarity
        @c ig.Checkbox("Reverse polarity", &reverse_ref)
        CONTROL_STATE.reverse_polarity = reverse_ref

        deadband_ref = Ref(Cfloat(CONTROL_STATE.deadband))
        if ig.InputFloat("Error deadband (C)", deadband_ref, 0.01, 0.1, "%.2f")
            CONTROL_STATE.deadband = max(0.0, Float64(deadband_ref[]))
        end
        if ig.IsItemHovered()
            ig.BeginTooltip()
            ig.TextUnformatted("Controller ignores errors smaller than this.")
            ig.TextUnformatted("Use this to stop 0.1 C noise from jittering the output.")
            ig.EndTooltip()
        end

        ig.Separator()
        ig.TextUnformatted("PID gains")
        Kp_ref = Ref(Cfloat(CONTROL_STATE.Kp))
        if ig.InputFloat("Kp", Kp_ref, 0.1, 1.0, "%.3f")
            CONTROL_STATE.Kp = Float64(Kp_ref[])
        end
        Ki_ref = Ref(Cfloat(CONTROL_STATE.Ki))
        if ig.InputFloat("Ki", Ki_ref, 0.001, 0.01, "%.4f")
            CONTROL_STATE.Ki = Float64(Ki_ref[])
        end
        Kd_ref = Ref(Cfloat(CONTROL_STATE.Kd))
        if ig.InputFloat("Kd", Kd_ref, 0.001, 0.01, "%.4f")
            CONTROL_STATE.Kd = Float64(Kd_ref[])
        end

        if ARDUINO_STATE.comm_failed
            ig.Separator()
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.0, 0.0, 1.0))
            scale = ig.GetWindowFontScale()
            ig.SetWindowFontScale(1.5f0)
            ig.TextUnformatted("LOST CONTROL")
            ig.SetWindowFontScale(scale)
            ig.TextUnformatted(ARDUINO_STATE.comm_error_msg)
            ig.PopStyleColor()
        end

        if CAMERA_STATE.feed_lost
            ig.Separator()
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.5, 0.0, 1.0))
            scale = ig.GetWindowFontScale()
            ig.SetWindowFontScale(1.4f0)
            ig.TextUnformatted("CAMERA FEED LOST")
            ig.SetWindowFontScale(scale)
            ig.TextUnformatted(CAMERA_STATE.feed_lost_msg)
            ig.PopStyleColor()
        end

        ig.Separator()
        ig.TextUnformatted("Output duty: $(CONTROL_STATE.output)%")
    end
end

function draw_calibration_panel()
    cal = lock(CAMERA_STATE.lock) do
        CAMERA_STATE.cal
    end
    cal_header_flags = cal === nothing ? ig.lib.ImGuiTreeNodeFlags_DefaultOpen : Cint(0)
    if ig.CollapsingHeader("Calibration", cal_header_flags)
        ig.TextUnformatted("Manual calibration")
        offset_ref = Ref(Cfloat(CONTROL_STATE.cal_manual_offset))
        if ig.InputFloat("Offset (C)", offset_ref, 0.01, 0.1, "%.3f")
            CONTROL_STATE.cal_manual_offset = Float64(offset_ref[])
        end
        gain_ref = Ref(Cfloat(CONTROL_STATE.cal_manual_gain))
        if ig.InputFloat("Gain", gain_ref, 0.001, 0.01, "%.4f")
            CONTROL_STATE.cal_manual_gain = Float64(gain_ref[])
        end
        if ig.Button("Set calibration")
            set_manual_calibration!(CONTROL_STATE.cal_manual_offset, CONTROL_STATE.cal_manual_gain)
            sync_state_to_settings!()
        end

        if cal !== nothing
            ig.Separator()
            ig.TextUnformatted("Loaded calibration metadata:")
            ig.TextUnformatted("  Ref temp: $(@sprintf("%.2f", cal.reference_temp_c)) C")
            ig.TextUnformatted("  Raw mean: $(@sprintf("%.2f", cal.lepton_raw_mean_c)) C")
            ig.TextUnformatted("  Pixels:   $(cal.n_pixels)")
        else
            ig.Separator()
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.5, 0.0, 1.0))
            ig.TextUnformatted("No calibration loaded — temperatures are raw.")
            ig.PopStyleColor()
        end

        ig.Separator()
        ig.TextUnformatted("Single-point capture")
        ref_ref = Ref(Cfloat(CONTROL_STATE.cal_ref_temp))
        if ig.InputFloat("Reference temp (C)", ref_ref, 0.1, 1.0, "%.2f")
            CONTROL_STATE.cal_ref_temp = Float64(ref_ref[])
        end
        if ig.Button("Capture single-point")
            capture_single_point_calibration!(CONTROL_STATE.cal_ref_temp)
            sync_state_to_settings!()
        end

        ig.Separator()
        ig.TextUnformatted("Two-point upgrade")
        hot_ref_ref = Ref(Cfloat(CONTROL_STATE.cal_hot_ref_temp))
        if ig.InputFloat("Hot reference temp (C)", hot_ref_ref, 0.1, 1.0, "%.2f")
            CONTROL_STATE.cal_hot_ref_temp = Float64(hot_ref_ref[])
        end
        if cal === nothing
            ig.TextUnformatted("Capture a single-point calibration first.")
        elseif ig.Button("Upgrade to two-point")
            upgrade_two_point_calibration!(CONTROL_STATE.cal_hot_ref_temp)
            sync_state_to_settings!()
        end

        ig.Separator()
        if ig.Button("Clear calibration")
            lock(CAMERA_STATE.lock) do
                CAMERA_STATE.cal = nothing
            end
            CONTROL_STATE.cal_manual_offset = 0.0
            CONTROL_STATE.cal_manual_gain = 1.0
            sync_state_to_settings!()
            add_log!(LOG_WINDOW, "Calibration cleared")
        end
    end
end

function set_manual_calibration!(offset::Float64, gain::Float64)
    existing = lock(CAMERA_STATE.lock) do
        CAMERA_STATE.cal
    end
    ts = round(Int, time())
    if existing !== nothing
        cal = Lepton2.Calibration(
            offset, gain, existing.reference_temp_c,
            existing.lepton_raw_mean_c, existing.n_pixels, ts)
    else
        cal = Lepton2.Calibration(offset, gain, 0.0, 0.0, 0, ts)
    end
    lock(CAMERA_STATE.lock) do
        CAMERA_STATE.cal = cal
    end
    CONTROL_STATE.cal_manual_offset = offset
    CONTROL_STATE.cal_manual_gain = gain
    add_log!(LOG_WINDOW, "Set manual calibration: offset $(@sprintf("%.3f", offset)) C, gain $(@sprintf("%.4f", gain))")
end

function capture_single_point_calibration!(ref_temp_c::Float64)
    image = lock(CAMERA_STATE.lock) do
        CAMERA_STATE.image
    end
    if image === nothing
        add_log!(LOG_WINDOW, "Calibration capture failed: no camera frame")
        return
    end
    raw_mean_c, n_pixels = Lepton2.measure_roi_temperature(image)
    offset = raw_mean_c - ref_temp_c
    ts = round(Int, time())
    cal = Lepton2.Calibration(offset, 1.0, ref_temp_c, raw_mean_c, n_pixels, ts)
    lock(CAMERA_STATE.lock) do
        CAMERA_STATE.cal = cal
    end
    CONTROL_STATE.cal_manual_offset = offset
    CONTROL_STATE.cal_manual_gain = 1.0
    add_log!(LOG_WINDOW, "Captured single-point calibration: offset $(@sprintf("%.3f", offset)) C (n=$n_pixels)")
end

function upgrade_two_point_calibration!(hot_ref_temp_c::Float64)
    image, cold_cal = lock(CAMERA_STATE.lock) do
        (CAMERA_STATE.image, CAMERA_STATE.cal)
    end
    if image === nothing
        add_log!(LOG_WINDOW, "Two-point upgrade failed: no camera frame")
        return
    end
    if cold_cal === nothing
        add_log!(LOG_WINDOW, "Two-point upgrade failed: no existing single-point calibration")
        return
    end
    try
        cal = Lepton2.upgrade_to_two_point(cold_cal, hot_ref_temp_c, image)
        lock(CAMERA_STATE.lock) do
            CAMERA_STATE.cal = cal
        end
        CONTROL_STATE.cal_manual_offset = cal.offset_c
        CONTROL_STATE.cal_manual_gain = cal.gain
        add_log!(LOG_WINDOW, "Upgraded to two-point calibration: gain $(@sprintf("%.4f", cal.gain)), offset $(@sprintf("%.3f", cal.offset_c)) C")
    catch e
        add_log!(LOG_WINDOW, "Two-point upgrade failed: $e")
    end
end

function draw_log_panel()
    if ig.CollapsingHeader("Log", ig.lib.ImGuiTreeNodeFlags_DefaultOpen)
        if ig.Button("Clear")
            empty!(LOG_WINDOW.messages)
        end
        ig.SameLine()
        @c ig.Checkbox("Auto-scroll", &LOG_WINDOW.auto_scroll)

        ig.BeginChild("log_scroll", ig.ImVec2(0, 150), true)
        for msg in LOG_WINDOW.messages
            ig.PushTextWrapPos(0.0f0)
            ig.TextUnformatted(msg)
            ig.PopTextWrapPos()
        end
        if LOG_WINDOW.auto_scroll && ig.GetScrollY() < ig.GetScrollMaxY()
            ig.SetScrollHereY(1.0)
        end
        ig.EndChild()
    end
end

# ───────────────────────────── Main feed ──────────────────────────────────────

function draw_feed()
    ig.TextUnformatted("Live thermal feed - click to select the control point")

    if UI.tex_id == 0
        ig.TextUnformatted("No camera feed available.")
        return
    end

    plot_height = 250
    spacing = 12
    avail = ig.GetContentRegionAvail()
    tex_w, tex_h = UI.tex_size
    aspect = Float32(tex_w) / Float32(tex_h)
    image_avail_h = max(Float32(1.0), Float32(avail.y) - plot_height - spacing)
    image_avail_w = Float32(avail.x)
    avail_aspect = image_avail_w / max(image_avail_h, 1.0f0)
    if avail_aspect > aspect
        h = image_avail_h
        w = h * aspect
    else
        w = image_avail_w
        h = w / aspect
    end

    cursor = ig.GetCursorScreenPos()
    tex_ref = ig.ImTextureRef(UInt64(UI.tex_id))
    ig.Image(tex_ref, ig.ImVec2(w, h))

    handle_feed_click(cursor, w, h)
    draw_feed_overlay(cursor, w, h)

    # Cursor is already below the image here; just draw the plot.
    if CONTROL_STATE.point === nothing
        ig.TextUnformatted("Click the feed above to select a control point.")
    else
        draw_temp_plot()
    end
end

function handle_feed_click(cursor, w, h)
    if !ig.IsItemHovered() || !ig.IsMouseClicked(0)
        return
    end
    mouse = ig.GetMousePos()
    u = clamp((mouse.x - cursor.x) / w, 0.0f0, 1.0f0)
    v = clamp((mouse.y - cursor.y) / h, 0.0f0, 1.0f0)

    local native_h, native_w, temps
    lock(CAMERA_STATE.lock) do
        if CAMERA_STATE.temps === nothing || CAMERA_STATE.image === nothing
            return
        end
        native_h, native_w = size(CAMERA_STATE.image)
        temps = CAMERA_STATE.temps
    end
    # If temps is not defined because the lock block returned early, bail out.
    @isdefined(temps) || return

    col = clamp(floor(Int, u * native_w) + 1, 1, native_w)
    row = clamp(floor(Int, v * native_h) + 1, 1, native_h)
    temp = temps[row, col]

    CONTROL_STATE.point = (row, col)
    CONTROL_STATE.setpoint = temp
    CONTROL_STATE.integral = 0.0
    CONTROL_STATE.last_error = 0.0
    add_log!(LOG_WINDOW, "Set control point to ($row, $col) = $(@sprintf("%.2f", temp)) C")
end

function draw_feed_overlay(cursor, w, h)
    # Optional on-image overlay text drawn directly on the window draw list so
    # it doesn't disturb the layout cursor.
    if CONTROL_STATE.point === nothing
        return
    end
    local temp
    lock(CAMERA_STATE.lock) do
        if CAMERA_STATE.temps !== nothing
            row, col = CONTROL_STATE.point
            if 1 <= row <= size(CAMERA_STATE.temps, 1) && 1 <= col <= size(CAMERA_STATE.temps, 2)
                temp = CAMERA_STATE.temps[row, col]
            end
        end
    end
    @isdefined(temp) || return

    dl = ig.GetWindowDrawList()
    col = ig.GetColorU32(ig.ImVec4(1.0, 1.0, 1.0, 1.0))
    ig.AddText(dl, ig.ImVec2(Float32(cursor.x + 8), Float32(cursor.y + 8)), col,
               "SP: $(@sprintf("%.2f", CONTROL_STATE.setpoint)) C")
    ig.AddText(dl, ig.ImVec2(Float32(cursor.x + 8), Float32(cursor.y + 36)), col,
               "PV: $(@sprintf("%.2f", temp)) C")
end

function draw_temp_plot()
    data, setpoint = lock(CONTROL_STATE.lock) do
        (copy(CONTROL_STATE.temp_history), CONTROL_STATE.setpoint)
    end
    length(data) < 2 && return

    now = time()
    start_idx = findfirst(t -> t[1] >= now - 60.0, data)
    start_idx === nothing && return
    view = @view data[start_idx:end]
    length(view) < 2 && return

    # Time is negative seconds relative to now (e.g. -60 s is one minute ago).
    ts = Float32[t - now for (t, _) in view]
    temps = Float32[temp for (_, temp) in view]

    # Fit the Y axis to the data and the setpoint, with a small margin.
    t_min, t_max = extrema(temps)
    y_min = min(t_min, Float32(setpoint)) - 1.0f0
    y_max = max(t_max, Float32(setpoint)) + 1.0f0

    if ImPlot.BeginPlot("Point temperature history", ig.ImVec2(-1, 250))
        ImPlot.SetupAxes("Time (s)", "Temperature (C)")
        ImPlot.SetupAxisLimits(ImPlot.ImAxis_X1, -60.0, 0.0, ImPlot.ImPlotCond_Always)
        ImPlot.SetupAxisLimits(ImPlot.ImAxis_Y1, y_min, y_max, ImPlot.ImPlotCond_Always)
        ImPlot.PlotLine("PV", ts, temps)
        ImPlot.PlotInfLines("SP", Float32[setpoint];
                            spec=ImPlot.ImPlotSpec(Flags=ImPlot.ImPlotInfLinesFlags_Horizontal))
        ImPlot.EndPlot()
    end
end

# ───────────────────────────── Camera task ────────────────────────────────────

function check_overtemp!(temps::Matrix{Float64})
    max_temp = maximum(temps)
    limit = CONTROL_STATE.safety_max_temp
    if max_temp > limit
        lock(CONTROL_STATE.lock) do
            CONTROL_STATE.enabled = false
            CONTROL_STATE.output = 0
            CONTROL_STATE.integral = 0.0
            CONTROL_STATE.last_error = 0.0
        end
        if !CAMERA_STATE.overtemp
            CAMERA_STATE.overtemp = true
            msg = "SAFETY: max scene temp $(@sprintf("%.2f", max_temp)) C > $(@sprintf("%.1f", limit)) C; output disabled"
            CAMERA_STATE.overtemp_msg = msg
            add_log!(LOG_WINDOW, msg)
        end
    else
        if CAMERA_STATE.overtemp
            CAMERA_STATE.overtemp = false
            CAMERA_STATE.overtemp_msg = ""
            add_log!(LOG_WINDOW, "SAFETY: max scene temp back below 70 C")
        end
    end
    return nothing
end

function start_camera()
    CAMERA_STATE.running || (CAMERA_STATE.running = true)
    CAMERA_STATE.error_msg = ""
    CAMERA_STATE.overtemp = false
    CAMERA_STATE.overtemp_msg = ""
    CAMERA_STATE.feed_lost = false
    CAMERA_STATE.feed_lost_msg = ""
    CAMERA_STATE.last_frame_time = time()
    add_log!(LOG_WINDOW, "Starting camera on $(CAMERA_STATE.dev)")

    try
        Lepton2.stream(CAMERA_STATE.dev; verbose=false, n_warmup=3) do image, tele0, width, height
            if !CAMERA_STATE.running
                throw(InterruptException())
            end

            temps = (Int.(image) .- 27315) ./ 100.0
            cal = CAMERA_STATE.cal
            if cal !== nothing
                temps = Lepton2.apply_calibration(temps, cal)
            end

            # Safety guard: shut down output if any part of the scene exceeds 70 C.
            check_overtemp!(temps)

            rgb = Lepton2.colorize(image)
            big = Lepton2.upscale_nn(rgb, UI.upscale)

            if UI.show_scale
                tmin, tmax = extrema(temps)
                Lepton2.draw_scale!(big, tmin, tmax; bar_width=24)
            end

            if CONTROL_STATE.point !== nothing
                row, col = CONTROL_STATE.point
                uh, uw = size(big, 1), size(big, 2)
                if 1 <= row <= size(image, 1) && 1 <= col <= size(image, 2)
                    cx = (col - 1) * UI.upscale + UI.upscale ÷ 2
                    cy = (row - 1) * UI.upscale + UI.upscale ÷ 2
                    Lepton2.draw_crosshair!(big, cx, cy,
                                            (UInt8(0), UInt8(255), UInt8(0)), 8)
                    # Record point temperature for the history plot.
                    pt = temps[row, col]
                    lock(CONTROL_STATE.lock) do
                        push!(CONTROL_STATE.temp_history, (time(), pt))
                        cutoff = time() - 60.0
                        idx = findfirst(t -> t[1] >= cutoff, CONTROL_STATE.temp_history)
                        if idx !== nothing && idx > 1
                            deleteat!(CONTROL_STATE.temp_history, 1:idx-1)
                        end
                    end
                end
            end

            lock(CAMERA_STATE.lock) do
                CAMERA_STATE.image = image
                CAMERA_STATE.telemetry = tele0
                CAMERA_STATE.temps = temps
                CAMERA_STATE.rgb = big
                CAMERA_STATE.error_msg = ""
                CAMERA_STATE.last_frame_time = time()
                if CAMERA_STATE.feed_lost
                    CAMERA_STATE.feed_lost = false
                    CAMERA_STATE.feed_lost_msg = ""
                    add_log!(LOG_WINDOW, "Camera feed restored")
                end
            end
        end
    catch e
        if e isa InterruptException
            add_log!(LOG_WINDOW, "Camera stopped")
        else
            msg = "Camera error: $e"
            lock(CAMERA_STATE.lock) do
                CAMERA_STATE.error_msg = msg
            end
            add_log!(LOG_WINDOW, msg)
        end
    finally
        CAMERA_STATE.running = false
        CAMERA_STATE.task = nothing
    end
end

function stop_camera()
    CAMERA_STATE.running = false
    add_log!(LOG_WINDOW, "Stopping camera...")
end

function run_ffc_for_camera()
    was_running = CAMERA_STATE.running
    try
        if was_running
            add_log!(LOG_WINDOW, "Stopping stream for FFC...")
            stop_camera()
            if CAMERA_STATE.task !== nothing
                wait(CAMERA_STATE.task)
            end
        end

        add_log!(LOG_WINDOW, "Setting FFC mode to manual...")
        Lepton2.set_ffc_manual(CAMERA_STATE.dev)
        add_log!(LOG_WINDOW, "FFC mode set to manual")

        add_log!(LOG_WINDOW, "Running FFC normalization...")
        Lepton2.USB.with_device() do devh
            # The Lepton often replies COMMAND_NOT_ALLOWED/BUSY to the initial
            # trigger, but the official SDK ignores that and polls status until
            # the normalization finishes.
            Lepton2.USB.custom_run(devh, Lepton2.USB.CID_SYS_FFC_NORMALIZATION)
            ready = false
            for i in 1:50
                res, data = Lepton2.USB.custom_get(devh, Lepton2.USB.CID_SYS_FFC_STATUS, 2)
                if res == 0 && length(data) >= 2
                    status = UInt16(data[1]) | (UInt16(data[2]) << 8)
                    if status == 0
                        ready = true
                        break
                    end
                end
                sleep(0.1)
            end
            ready || error("FFC did not complete within timeout")
        end
        add_log!(LOG_WINDOW, "FFC normalization complete")

        if was_running
            add_log!(LOG_WINDOW, "Restarting stream...")
            CAMERA_STATE.task = errormonitor(Threads.@spawn start_camera())
        end
    catch e
        msg = "FFC failed: $e"
        add_log!(LOG_WINDOW, msg)
        lock(CAMERA_STATE.lock) do
            CAMERA_STATE.error_msg = msg
        end
    end
end

# ───────────────────────────── Arduino helpers ────────────────────────────────

function connect_arduino()
    if isempty(ARDUINO_STATE.port)
        add_log!(LOG_WINDOW, "No serial port configured")
        return
    end
    try
        add_log!(LOG_WINDOW, "Connecting to $(ARDUINO_STATE.port)")
        sp = open_port(ARDUINO_STATE.port)
        ARDUINO_STATE.sp = sp
        ARDUINO_STATE.connected = true
        ARDUINO_STATE.last_status = get_status(sp)
        ARDUINO_STATE.last_duty = ARDUINO_STATE.last_status.percent
        add_log!(LOG_WINDOW, "Connected: $(ARDUINO_STATE.last_status)")
        ARDUINO_STATE.comm_failed = false
        ARDUINO_STATE.comm_error_msg = ""
        start_control_loop()
    catch e
        ARDUINO_STATE.connected = false
        ARDUINO_STATE.sp = nothing
        add_log!(LOG_WINDOW, "Connect failed: $e")
    end
end

"""Thread-safe wrapper for setting the Arduino PWM duty.

Also flags a comm failure and disables control if the Arduino stops responding."""
function set_arduino_duty!(percent::Int)::Bool
    sp = ARDUINO_STATE.sp
    if sp === nothing || !isopen(sp)
        if ARDUINO_STATE.connected
            ARDUINO_STATE.comm_failed = true
            ARDUINO_STATE.comm_error_msg = "Lost control: serial port closed while connected"
        end
        return false
    end
    lock(ARDUINO_STATE.lock) do
        try
            ack = set_duty(sp, percent)
            ARDUINO_STATE.last_duty = ack
            ARDUINO_STATE.comm_failed = false
            ARDUINO_STATE.comm_error_msg = ""
            return true
        catch e
            ARDUINO_STATE.comm_failed = true
            ARDUINO_STATE.comm_error_msg = "Lost control: Arduino not responding ($e)"
            return false
        end
    end
end

function disconnect_arduino()
    CONTROL_STATE.enabled = false
    ARDUINO_STATE.connected = false
    # Give the background control loop time to finish its current iteration
    # before we seize the serial port.
    sleep(0.2)
    try
        if ARDUINO_STATE.sp !== nothing && isopen(ARDUINO_STATE.sp)
            try
                set_arduino_duty!(0)
            catch e
                add_log!(LOG_WINDOW, "Could not zero duty on disconnect: $e")
            end
            close_port(ARDUINO_STATE.sp)
        end
    catch e
        add_log!(LOG_WINDOW, "Disconnect error: $e")
    finally
        ARDUINO_STATE.sp = nothing
        ARDUINO_STATE.last_duty = 0
        ARDUINO_STATE.last_status = nothing
        add_log!(LOG_WINDOW, "Disconnected")
    end
end

function refresh_arduino_status()
    if ARDUINO_STATE.sp === nothing || !isopen(ARDUINO_STATE.sp)
        return
    end
    try
        st = get_status(sp)
        ARDUINO_STATE.last_status = st
        ARDUINO_STATE.last_duty = st.percent
        ARDUINO_STATE.comm_failed = false
        ARDUINO_STATE.comm_error_msg = ""
    catch e
        ARDUINO_STATE.comm_failed = true
        ARDUINO_STATE.comm_error_msg = "Lost control: Arduino not responding ($e)"
        add_log!(LOG_WINDOW, "Status read failed: $e")
    end
end

# ───────────────────────────── Control loop ───────────────────────────────────

function start_control_loop()
    if CONTROL_STATE.task !== nothing && !istaskdone(CONTROL_STATE.task)
        return
    end
    CONTROL_STATE.task = errormonitor(Threads.@spawn control_loop())
end

const FEED_LOSS_TIMEOUT = 2.0

function control_loop()
    while true
        sleep(CONTROL_STATE.interval)

        enabled, setpoint, Kp, Ki, Kd, reverse_polarity, deadband, point = lock(CONTROL_STATE.lock) do
            return (
                CONTROL_STATE.enabled,
                CONTROL_STATE.setpoint,
                CONTROL_STATE.Kp,
                CONTROL_STATE.Ki,
                CONTROL_STATE.Kd,
                CONTROL_STATE.reverse_polarity,
                CONTROL_STATE.deadband,
                CONTROL_STATE.point,
            )
        end

        # Require a calibration before controlling.
        cal_missing = lock(CAMERA_STATE.lock) do
            CAMERA_STATE.cal === nothing
        end
        if enabled && cal_missing
            enabled = false
            lock(CONTROL_STATE.lock) do
                CONTROL_STATE.enabled = false
                CONTROL_STATE.output = 0
                CONTROL_STATE.integral = 0.0
                CONTROL_STATE.last_error = 0.0
            end
            add_log!(LOG_WINDOW, "Control disabled: calibration required")
        end

        # Feed-loss watchdog: no new frame means no feedback; shut down control.
        if enabled && CAMERA_STATE.running &&
           time() - CAMERA_STATE.last_frame_time > FEED_LOSS_TIMEOUT
            enabled = false
            lock(CONTROL_STATE.lock) do
                CONTROL_STATE.enabled = false
                CONTROL_STATE.output = 0
                CONTROL_STATE.integral = 0.0
                CONTROL_STATE.last_error = 0.0
            end
            if !CAMERA_STATE.feed_lost
                CAMERA_STATE.feed_lost = true
                msg = "SAFETY: camera feed lost; control disabled"
                CAMERA_STATE.feed_lost_msg = msg
                add_log!(LOG_WINDOW, msg)
            end
        end

        if !enabled
            if ARDUINO_STATE.last_duty != 0
                try
                    set_arduino_duty!(0)
                catch e
                    add_log!(LOG_WINDOW, "Zero duty on disable failed: $e")
                end
            end
            CONTROL_STATE.output = 0
            CONTROL_STATE.integral = 0.0
            CONTROL_STATE.last_error = 0.0
            continue
        end

        temp = lock(CAMERA_STATE.lock) do
            if point !== nothing && CAMERA_STATE.temps !== nothing
                row, col = point
                if 1 <= row <= size(CAMERA_STATE.temps, 1) && 1 <= col <= size(CAMERA_STATE.temps, 2)
                    return CAMERA_STATE.temps[row, col]
                end
            end
            return nothing
        end
        temp === nothing && continue

        if ARDUINO_STATE.sp === nothing || !isopen(ARDUINO_STATE.sp)
            continue
        end

        err = setpoint - temp

        # Deadband: hold the last output while the error is within the band.
        # This prevents measurement noise from causing tiny PWM changes.
        if abs(err) <= deadband
            CONTROL_STATE.output = ARDUINO_STATE.last_duty
            continue
        end

        CONTROL_STATE.integral += err * CONTROL_STATE.interval
        if abs(Ki) > 1e-9
            imax = 100.0 / abs(Ki)
            CONTROL_STATE.integral = clamp(CONTROL_STATE.integral, -imax, imax)
        end
        deriv = (err - CONTROL_STATE.last_error) / CONTROL_STATE.interval
        output = Kp * err + Ki * CONTROL_STATE.integral + Kd * deriv
        reverse_polarity && (output = -output)
        output_i = clamp(round(Int, output), -100, 100)
        CONTROL_STATE.last_error = err

        if output_i != ARDUINO_STATE.last_duty
            ok = false
            try
                ok = set_arduino_duty!(output_i)
            catch e
                add_log!(LOG_WINDOW, "Set duty failed: $e")
            end
            if ok
                CONTROL_STATE.output = output_i
            else
                lock(CONTROL_STATE.lock) do
                    CONTROL_STATE.enabled = false
                    CONTROL_STATE.output = 0
                    CONTROL_STATE.integral = 0.0
                    CONTROL_STATE.last_error = 0.0
                end
            end
        end
    end
end

# ───────────────────────────── Calibration helpers ────────────────────────────

function load_control_calibration()
    path = CONTROL_STATE.cal_path
    if isempty(path)
        lock(CAMERA_STATE.lock) do
            CAMERA_STATE.cal = nothing
        end
        return
    end
    if !isfile(path)
        add_log!(LOG_WINDOW, "Calibration file not found: $path")
        return
    end
    try
        cal = Lepton2.load_calibration(path)
        if cal !== nothing
            lock(CAMERA_STATE.lock) do
                CAMERA_STATE.cal = cal
            end
            add_log!(LOG_WINDOW, "Loaded calibration: offset $(@sprintf("%.2f", cal.offset_c)) C")
        else
            add_log!(LOG_WINDOW, "Failed to parse calibration file")
        end
    catch e
        add_log!(LOG_WINDOW, "Calibration load error: $e")
    end
    # Keep the displayed buffer in sync with the parsed path.
    fill!(CONTROL_STATE.cal_path_buf, 0)
    bytes = Vector{UInt8}(CONTROL_STATE.cal_path)
    len = min(length(bytes), length(CONTROL_STATE.cal_path_buf) - 1)
    copyto!(CONTROL_STATE.cal_path_buf, 1, bytes, 1, len)
end

# ───────────────────────────── Misc helpers ───────────────────────────────────

function current_control_temperature()
    lock(CAMERA_STATE.lock) do
        if CONTROL_STATE.point !== nothing && CAMERA_STATE.temps !== nothing
            row, col = CONTROL_STATE.point
            if 1 <= row <= size(CAMERA_STATE.temps, 1) && 1 <= col <= size(CAMERA_STATE.temps, 2)
                return CAMERA_STATE.temps[row, col]
            end
        end
        return nothing
    end
end

function _null_terminated_string(buf::Vector{UInt8})
    len = findfirst(==(0x00), buf)
    len === nothing ? String(buf) : String(buf[1:len-1])
end
