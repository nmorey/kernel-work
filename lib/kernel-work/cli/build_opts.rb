module KernelWork
    module CLI
        # Encapsulates build configuration options and CLI flags for kernel build operations
        class BuildOpts < LinuxBuildOpts
            # Initialize build options from CLI options hash, existing LinuxBuildOpts, or defaults
            # @param opts [Hash, LinuxBuildOpts, nil] CLI options hash or existing LinuxBuildOpts
            def initialize(opts = nil)
                if opts.is_a?(Hash)
                    verbose_val = if opts.key?(:build_verbose) && !opts[:build_verbose].nil?
                                      opts[:build_verbose]
                                  elsif opts.key?(:verbose) && !opts[:verbose].nil?
                                      opts[:verbose]
                                  end

                    full_val = if opts.key?(:oldconfig_full) && !opts[:oldconfig_full].nil?
                                   opts[:oldconfig_full]
                               elsif opts.key?(:full) && !opts[:full].nil?
                                   opts[:full]
                               end

                    super(
                        arch: opts[:arch],
                        j: opts[:j],
                        cc: opts[:cc],
                        hostcc: opts[:hostcc],
                        verbose: verbose_val,
                        old_kernel: opts[:old_kernel],
                        full: full_val,
                        build: opts[:build],
                        build_subset: opts[:build_subset]
                    )
                elsif opts.is_a?(LinuxBuildOpts)
                    super(
                        arch: opts.arch,
                        j: opts.j,
                        cc: opts.cc,
                        hostcc: opts.hostcc,
                        verbose: opts.verbose,
                        old_kernel: opts.old_kernel,
                        full: opts.full,
                        build: opts.build,
                        build_subset: opts.build_subset
                    )
                else
                    super()
                end
            end

            # Construct a BuildOpts instance from a Hash, LinuxBuildOpts, or nil
            # @param opts [Hash, LinuxBuildOpts, nil] Source options
            # @return [BuildOpts] Build options instance
            def self.from_opts(opts)
                return opts if opts.is_a?(BuildOpts)
                return new(opts) if opts.is_a?(LinuxBuildOpts)
                return new if opts.nil? || !opts.is_a?(Hash)
                if opts[:build_opts].is_a?(BuildOpts)
                    b_opts = opts[:build_opts]
                    b_opts.build = opts[:build] if opts.key?(:build) && !opts[:build].nil?
                    b_opts.arch = opts[:arch].to_sym if opts.key?(:arch) && !opts[:arch].nil?
                    b_opts.j = opts[:j] if opts.key?(:j) && !opts[:j].nil?
                    b_opts.cc = opts[:cc] if opts.key?(:cc) && !opts[:cc].nil?
                    b_opts.hostcc = opts[:hostcc] if opts.key?(:hostcc) && !opts[:hostcc].nil?
                    b_opts.verbose = opts[:build_verbose] if opts.key?(:build_verbose) && !opts[:build_verbose].nil?
                    b_opts.verbose = opts[:verbose] if opts.key?(:verbose) && !opts[:verbose].nil?
                    b_opts.old_kernel = opts[:old_kernel] if opts.key?(:old_kernel) && !opts[:old_kernel].nil?
                    b_opts.full = opts[:oldconfig_full] if opts.key?(:oldconfig_full) && !opts[:oldconfig_full].nil?
                    b_opts.full = opts[:full] if opts.key?(:full) && !opts[:full].nil?
                    b_opts.build_subset = Array(opts[:build_subset]) if opts.key?(:build_subset) && !opts[:build_subset].nil?
                    return b_opts
                end
                return new(opts[:build_opts]) if opts[:build_opts].is_a?(LinuxBuildOpts)

                new(opts)
            end

            # Add target architecture option (-a / --arch) to OptionParser
            # @param opts_parser [OptionParser] Option parser
            # @param target [Hash, LinuxBuildOpts] Options destination
            # @return [void]
            def self.add_arch_option(opts_parser, target)
                b_opts = target.is_a?(LinuxBuildOpts) ? target : (target[:build_opts] ||= new)
                target[:arch] = b_opts.arch if target.is_a?(Hash) && target[:arch].nil?
                supported = Linux.supported_archs.map { |x, _y| x }.join(", ")
                opts_parser.on("-a", "--arch <arch>", String, "Arch to build for. Default=#{b_opts.arch}. Supported=#{supported}") do |val|
                    val_sym = val.to_sym
                    raise ("Unsupported arch '#{val_sym}'") if Linux.supported_archs[val_sym].nil?
                    b_opts.arch = val_sym
                    target[:arch] = val_sym if target.is_a?(Hash)
                end
            end

            # Add build options to OptionParser
            # @param opts_parser [OptionParser] Option parser
            # @param target [Hash, LinuxBuildOpts] Options destination
            # @param with_build [Boolean] Include -B / --build flag
            # @param with_build_default [Boolean, nil] Enable/Disable build mode by default
            # @param with_compiler [Boolean] Include -a, -j, -c, --hostcc
            # @param with_verbose [Boolean] Include -v / --verbose flag
            # @param with_old_kernel [Boolean] Include -o / --old-kernel flag
            # @param with_full [Boolean] Include -F / --full flag
            # @param with_subset [Boolean] Include -p, -I flags
            # @return [void]
            def self.add_options(opts_parser, target,
                                 with_build: false,
                                 with_build_default: nil,
                                 with_compiler: true,
                                 with_verbose: false,
                                 with_old_kernel: false,
                                 with_full: false,
                                 with_subset: false)
                b_opts = target.is_a?(LinuxBuildOpts) ? target : (target[:build_opts] ||= new)
                target[:build] = b_opts.build if target.is_a?(Hash) && target[:build].nil?

                if with_build
                    opts_parser.on("-B", "--[no-]build", "Build commit after applying.") do |val|
                        b_opts.build = val
                        target[:build] = val if target.is_a?(Hash)
                    end
                end
                if !with_build_default.nil?
                    b_opts.build = with_build_default
                    target[:build] = with_build_default if target.is_a?(Hash)
                end
                if with_compiler
                    add_arch_option(opts_parser, target)

                    default_j = begin
                        KernelWork.config.linux.build_opts.j
                    rescue StandardError
                        KernelWork.config.linux.default_j_opt rescue nil
                    end
                    opts_parser.on("-j<num>", Integer, "Number of // builds. Default '#{default_j}'") do |val|
                        b_opts.j = val
                        target[:j] = val if target.is_a?(Hash)
                    end

                    opts_parser.on("-c", "--cc <compiler>", String, "Override default compiler") do |val|
                        b_opts.cc = val
                        target[:cc] = val if target.is_a?(Hash)
                    end

                    opts_parser.on("--hostcc <compiler>", String, "Override default host compiler") do |val|
                        b_opts.hostcc = val
                        target[:hostcc] = val if target.is_a?(Hash)
                    end
                end

                if with_verbose
                    opts_parser.on("-v", "--verbose", "Build with V=1") do |_val|
                        b_opts.verbose = true
                        target[:build_verbose] = true if target.is_a?(Hash)
                    end
                end

                if with_old_kernel
                    opts_parser.on("-o", "--old-kernel", "Use M= option to build for old kernels") do |_val|
                        b_opts.old_kernel = true
                        target[:old_kernel] = true if target.is_a?(Hash)
                    end
                end

                if with_full
                    opts_parser.on("-F", "--full", "Do not disable MODVERSIONS.") do |_val|
                        b_opts.full = true
                        target[:oldconfig_full] = true if target.is_a?(Hash)
                    end
                end

                if with_subset
                    opts_parser.on("-p", "--path <path>", String, "Path to subtree to build. Can be specified multiple times.") do |val|
                        b_opts.build_subset << val
                        (target[:build_subset] ||= []) << val if target.is_a?(Hash)
                    end
                    opts_parser.on("-I", "--infiniband", String, "Build infiniband subtree") do |_val|
                        b_opts.build_subset << "drivers/infiniband"
                        (target[:build_subset] ||= []) << "drivers/infiniband" if target.is_a?(Hash)
                    end
                end
            end
        end
    end
end
