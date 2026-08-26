using ArgParse

function parse_commandline()
	s = ArgParseSettings()

	@add_arg_table! s begin
		"--debug"
			help = "Enables debug logging"
			action = :store_true
	end
	parsed_args = parse_args(s) # the result is a Dict{String,Any}
	# println("Parsed args:")
	# for (key,val) in parsed_args
	# 	println("  $key  =>  $(repr(val))")
	# end
	return parsed_args
end
