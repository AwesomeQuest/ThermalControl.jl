function draw_autotune_panel()
    if ig.CollapsingHeader("Auto-tune", ig.lib.ImGuiTreeNodeFlags_DefaultOpen)
        ig.TextUnformatted("Step-response PID estimator.")
        if CONTROL_STATE.point === nothing
            ig.PushStyleColor(ig.ImGuiCol_Text, ig.ImVec4(1.0, 0.5, 0.0, 1.0))
            ig.TextUnformatted("Select a control point on the feed first.")
            ig.PopStyleColor()
        end

        step_ref = Ref(Cint(CONTROL_STATE.tune_step_duty))
        if ig.InputInt("Step duty (%)", step_ref)
            CONTROL_STATE.tune_step_duty = clamp(step_ref[], -100, 100)
        end

        dur_ref = Ref(Cfloat(CONTROL_STATE.tune_duration))
        if ig.InputFloat("Duration (s)", dur_ref, 1.0, 5.0, "%.1f")
            CONTROL_STATE.tune_duration = max(1.0, Float64(dur_ref[]))
        end

        lambda_ref = Ref(Cfloat(CONTROL_STATE.tune_lambda))
        if ig.InputFloat("IMC lambda (s)", lambda_ref, 0.5, 2.0, "%.1f")
            CONTROL_STATE.tune_lambda = max(0.1, Float64(lambda_ref[]))
        end
        if ig.IsItemHovered()
            ig.BeginTooltip()
            ig.TextUnformatted("Desired closed-loop time constant.")
            ig.TextUnformatted("Smaller lambda = faster, more aggressive control.")
            ig.TextUnformatted("Larger lambda = slower, smoother, more robust control.")
            ig.EndTooltip()
        end

        if CONTROL_STATE.tuning
            if ig.Button("Stop auto-tune")
                CONTROL_STATE.tuning = false
            end
            ig.SameLine()
            ig.TextUnformatted("Tuning...")
        else
            if ig.Button("Start auto-tune")
                if ARDUINO_STATE.sp === nothing || !isopen(ARDUINO_STATE.sp)
                    add_log!(LOG_WINDOW, "Auto-tune failed: Arduino not connected")
                elseif CONTROL_STATE.point === nothing
                    add_log!(LOG_WINDOW, "Auto-tune failed: no control point selected")
                else
                    CONTROL_STATE.enabled = false
                    CONTROL_STATE.tuning = true
                    CONTROL_STATE.tune_task = errormonitor(Threads.@spawn run_autotune())
                end
            end
        end
    end
end

function run_autotune()
    step = CONTROL_STATE.tune_step_duty
    duration = CONTROL_STATE.tune_duration
    lambda = CONTROL_STATE.tune_lambda
    sample_interval = 0.2

    # Let the normal control loop finish before we take over the serial port.
    sleep(0.3)

    if ARDUINO_STATE.sp === nothing || !isopen(ARDUINO_STATE.sp)
        add_log!(LOG_WINDOW, "Auto-tune aborted: Arduino disconnected")
        CONTROL_STATE.tuning = false
        return
    end

    try
        add_log!(LOG_WINDOW, "Auto-tune: settling at 0% duty")
        set_arduino_duty!(0)
        sleep(2.0)

        baseline = Float64[]
        for _ in 1:5
            CONTROL_STATE.tuning || break
            sleep(sample_interval)
            temp = current_control_temperature()
            temp !== nothing && push!(baseline, temp)
        end
        if length(baseline) < 3
            add_log!(LOG_WINDOW, "Auto-tune failed: could not read baseline temperature")
            return
        end
        T0 = sum(baseline) / length(baseline)

        add_log!(LOG_WINDOW, "Auto-tune: applying step duty $(step)% for $(duration) s")
        set_arduino_duty!(step)
        step_start = time()
        data = Tuple{Float64,Float64}[]
        while time() - step_start < duration
            CONTROL_STATE.tuning || break
            sleep(sample_interval)
            temp = current_control_temperature()
            if temp !== nothing
                push!(data, (time() - step_start, temp))
            end
        end

        add_log!(LOG_WINDOW, "Auto-tune: restoring 0% duty")
        set_arduino_duty!(0)

        if length(data) < 10
            add_log!(LOG_WINDOW, "Auto-tune failed: not enough response data")
            return
        end

        # Estimate steady-state temperature from the last few samples.
        final_samples = data[max(1, end-4):end]
        T_final = sum(t[2] for t in final_samples) / length(final_samples)
        dT = T_final - T0

        if abs(dT) < 0.05
            add_log!(LOG_WINDOW, "Auto-tune failed: temperature change too small ($(@sprintf("%.3f", dT)) C)")
            return
        end

        # Process gain in C per percent duty. Use absolute value for tuning.
        K = dT / step

        # Estimate time constant as the time to reach 63.2% of the total change.
        target = T0 + 0.632 * dT
        tau = nothing
        for (t, temp) in data
            if dT > 0 ? temp >= target : temp <= target
                tau = t
                break
            end
        end
        if tau === nothing
            tau = data[end][1]
        end

        # IMC PI tuning for a first-order process.
        Kp = tau / (abs(K) * lambda)
        Ki = Kp / tau
        Kd = 0.0

        # If the response has the wrong sign, flip polarity so positive PID
        # output drives the temperature up.
        reverse = K < 0

        CONTROL_STATE.Kp = Kp
        CONTROL_STATE.Ki = Ki
        CONTROL_STATE.Kd = Kd
        CONTROL_STATE.reverse_polarity = reverse

        add_log!(LOG_WINDOW, "Auto-tune complete: K=$(@sprintf("%.3f", K)) C/%%, tau=$(@sprintf("%.2f", tau)) s")
        add_log!(LOG_WINDOW, "  Set Kp=$(@sprintf("%.3f", Kp)) Ki=$(@sprintf("%.4f", Ki)) reverse=$(reverse)")
    catch e
        add_log!(LOG_WINDOW, "Auto-tune error: $e")
    finally
        try
            set_arduino_duty!(0)
        catch
        end
        CONTROL_STATE.tuning = false
    end
end