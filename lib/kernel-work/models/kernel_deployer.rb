# frozen_string_literal: true

require 'set'
require 'tempfile'

module KernelWork
    # Handles deployment, installation, and testing of Linux kernels on remote or local targets.
    # Supports kexec fast reboot, GRUB boot configuration, and minimal lsmod module synchronization.
    class KernelDeployer < Common
        # Abstract base class representing a deployment target environment
        class Target < Common
            # @!attribute [r] opts
            #   @return [TargetOpts] Target configuration options
            attr_reader :opts

            # @!attribute [r] dry_run
            #   @return [Boolean] Whether running in dry-run mode
            attr_reader :dry_run

            # @!attribute [r] executor
            #   @return [Object, nil] Optional command executor
            attr_reader :executor

            # Initialize a new Target instance
            # @param opts [TargetOpts] Target options
            # @param dry_run [Boolean] Whether to execute in dry-run mode
            # @param executor [Object, nil] Optional command executor
            def initialize(opts, dry_run: false, executor: nil)
                @opts = opts
                @dry_run = !!dry_run
                @executor = executor
            end

            # Factory method to instantiate the appropriate Target subclass
            # @param target_opts [TargetOpts] Target options
            # @param dry_run [Boolean] Whether to execute in dry-run mode
            # @param executor [Object, nil] Optional command executor
            # @return [Target] Instance of LocalTarget or RemoteTarget
            def self.build(target_opts, dry_run: false, executor: nil)
                if target_opts.local?
                    LocalTarget.new(target_opts, dry_run: dry_run, executor: executor)
                else
                    RemoteTarget.new(target_opts, dry_run: dry_run, executor: executor)
                end
            end

            # Fetch active kernel module names from the target
            # @return [Array<String>] List of active kernel module names
            def fetch_lsmod
                output = run_target("cat /proc/modules 2>/dev/null || lsmod", capture: true, dry_run_return: "")
                output.lines.map do |line|
                    mod = line.split(/\s+/).first
                    mod ? mod.tr('-', '_') : nil
                end.compact.reject(&:empty?).uniq
            end

            # Calculate target destination path for kernel image based on boot method
            # @param kernel_release [String] Target kernel release version string
            # @param method [Symbol, nil] Boot method override (:kexec or :reboot)
            # @return [String] Absolute path to kernel image on target
            def kernel_dest_path(kernel_release, method: nil)
                boot_method = (method || @opts.reboot_method || :kexec).to_sym
                if boot_method == :kexec
                    "#{@opts.modules_dir}/#{kernel_release}/vmlinuz"
                else
                    "#{@opts.boot_dir}/vmlinuz-#{kernel_release}"
                end
            end

            # Calculate target destination path for initrd image based on boot method
            # @param kernel_release [String] Target kernel release version string
            # @param method [Symbol, nil] Boot method override (:kexec or :reboot)
            # @return [String] Absolute path to initrd image on target
            def initrd_dest_path(kernel_release, method: nil)
                boot_method = (method || @opts.reboot_method || :kexec).to_sym
                if boot_method == :kexec
                    "#{@opts.modules_dir}/#{kernel_release}/initrd"
                else
                    "#{@opts.boot_dir}/initrd-#{kernel_release}"
                end
            end

            # Synchronize kernel binary image to target boot directory
            # @param kernel_release [String] Target kernel release version string
            # @param kernel_image_path [String] Local path to kernel binary image
            # @return [void]
            def install_kernel(kernel_release, kernel_image_path)
                log(:INFO, "Deploying kernel image")
                dest = kernel_dest_path(kernel_release)
                run_target("mkdir -p #{File.dirname(dest)}")
                copy_to_target(kernel_image_path, dest)
            end

            # Synchronize kernel modules to target modules directory
            # @param kernel_release [String] Target kernel release version string
            # @param staging_dir [String] Local staging directory containing kernel modules
            # @param file_list [Array<String>, nil] List of relative files to sync, or nil for all
            # @return [void]
            def install_modules(kernel_release, staging_dir, file_list: nil)
                log(:INFO, "Deploying modules")
                dest = "#{@opts.modules_dir}/#{kernel_release}/"
                exclude_args = ["--exclude=vmlinuz*", "--exclude=initrd*"]
                if file_list && !file_list.empty?
                    file_list_content = file_list.join("\n") + "\n"
                    if @dry_run
                        log(:INFO, "[DRY-RUN] rsync --files-from=(#{file_list.length} files) #{staging_dir}/ -> #{dest}")
                        return
                    end

                    temp = Tempfile.new('kwork_modules')
                    begin
                        temp.write(file_list_content)
                        temp.flush
                        copy_to_target("#{staging_dir}/", dest, ["--files-from=#{temp.path}"] + exclude_args)
                    ensure
                        temp.close
                        temp.unlink
                    end
                else
                    copy_to_target("#{staging_dir}/", dest, exclude_args)
                end
            end

            # Run depmod and optionally dracut on the target
            # @param kernel_release [String] Target kernel release version string
            # @param run_dracut [Boolean] Whether to generate initrd via dracut
            # @return [void]
            def depmod_and_dracut(kernel_release, run_dracut: true)
                log(:INFO, "Rebuilding initrd")
                commands = ["depmod -a #{kernel_release}"]
                if run_dracut
                    commands << "dracut -f #{initrd_dest_path(kernel_release)} #{kernel_release}"
                end
                run_target(commands.join(" && "))
            end

            # Configure target GRUB bootloader to select test kernel for next boot
            # @param kernel_release [String] Target kernel release version string
            # @return [void]
            def grub_setup(kernel_release)
                log(:INFO, "Updating grub")
                target_cmd = "grub2-mkconfig -o /boot/grub2/grub.cfg && (grub2-reboot \"vmlinuz-#{kernel_release}\" || grub2-once \"vmlinuz-#{kernel_release}\" || true)"
                run_target(target_cmd)
            end

            # Boot target into newly installed kernel using kexec or reboot
            # @param kernel_release [String] Target kernel release version string
            # @param method [Symbol, nil] Boot method override (:kexec or :reboot)
            # @param update_grub [Boolean, nil] Whether to update GRUB boot order in reboot mode
            # @return [void]
            def boot(kernel_release, method: nil, update_grub: nil)
                return unless @opts.reboot

                boot_method = (method || @opts.reboot_method || :kexec).to_sym
                if boot_method == :kexec
                    k_path = kernel_dest_path(kernel_release, method: :kexec)
                    i_path = initrd_dest_path(kernel_release, method: :kexec)
                    target_cmd = "kexec -l #{k_path} --initrd=#{i_path} --reuse-cmdline && systemctl kexec"
                    log(:INFO, "Rebooting target via kexec...") unless @dry_run
                    run_target(target_cmd, catch_err: true)
                else
                    should_update_grub = update_grub.nil? ? @opts.update_grub : update_grub
                    grub_setup(kernel_release) if should_update_grub
                    log(:INFO, "Rebooting target via systemctl reboot...") unless @dry_run
                    run_target("systemctl reboot", catch_err: true)
                end
            end

            # Hot-reload a single kernel module on the target without rebooting
            # @param local_ko_path [String] Local path to compiled .ko file
            # @return [void]
            def hot_reload_module(local_ko_path)
                file_base = File.basename(local_ko_path)
                mod_name = file_base.sub(/\.ko(\.zst|\.xz|\.gz)?$/, '').tr('-', '_')
                target_dest = "#{@opts.modules_dir}/$(uname -r)/extra/#{file_base}"

                run_target("mkdir -p #{@opts.modules_dir}/$(uname -r)/extra")
                copy_to_target(local_ko_path, target_dest)
                log(:INFO, "Deploying and reloading module #{mod_name} on #{@opts.name || @opts.host || 'local'}...") unless @dry_run
                run_target("modprobe -r #{mod_name} ; insmod #{target_dest} || modprobe #{mod_name}")
            end

            # Low-level execution of a command on the target environment
            # @param cmd [String] Shell command to execute on target
            # @param capture [Boolean] Whether to capture and return stdout
            # @param catch_err [Boolean] Whether runSystem should catch errors
            # @return [String, Integer] Output when capture is true, or exit status
            # @raise [NotImplementedError] Must be implemented by subclasses
            def exec_target(cmd, capture: false, catch_err: false)
                raise NotImplementedError, "#{self.class} must implement #exec_target"
            end

            # Copy local files to the target destination
            # @param local_src [String] Local source file or directory
            # @param target_dest [String] Target destination path
            # @param extra_args [Array<String>] Additional rsync CLI flags
            # @return [void]
            # @raise [NotImplementedError] Must be implemented by subclasses
            def copy_to_target(local_src, target_dest, extra_args = [])
                raise NotImplementedError, "#{self.class} must implement #copy_to_target"
            end

            protected

            # Execute a command on the target environment, intercepted during dry-run
            # @param cmd [String] Shell command to execute
            # @param capture [Boolean] Whether to capture and return stdout
            # @param catch_err [Boolean] Whether runSystem should catch errors
            # @param dry_run_return [Object] Value to return during dry run
            # @return [String, Integer] Stdout output when capture is true, or exit status
            def run_target(cmd, capture: false, catch_err: false, dry_run_return: "")
                if @dry_run
                    target_label = @opts.name || @opts.host || "local"
                    log(:INFO, "[DRY-RUN] (#{target_label}) #{cmd}")
                    return capture ? dry_run_return : 0
                end

                exec_target(cmd, capture: capture, catch_err: catch_err)
            end

            # Execute a command locally on the host machine, intercepted during dry-run
            # @param cmd [String] Shell command to execute
            # @param catch_err [Boolean] Whether runSystem should catch errors
            # @return [Integer] Exit status code
            def run_local(cmd, catch_err: false)
                if @dry_run
                    log(:INFO, "[DRY-RUN] #{cmd}")
                    0
                elsif @executor
                    @executor.runSystem(cmd, catch_err: catch_err)
                else
                    runSystem(cmd, catch_err: catch_err)
                end
            end
        end

        # Deployment target implementation for remote hosts via SSH and rsync
        class RemoteTarget < Target
            # Low-level execution of a command on the remote host via SSH
            # @param cmd [String] Command to execute on remote host
            # @param capture [Boolean] Whether to capture stdout
            # @param catch_err [Boolean] Whether to catch errors
            # @return [String, Integer] Output or exit code
            def exec_target(cmd, capture: false, catch_err: false)
                port_arg = (@opts.port && @opts.port.to_i != 22) ? "-p #{@opts.port} " : ""
                escaped_cmd = cmd.gsub('"', '\"')
                ssh_cmd = "ssh -o StrictHostKeyChecking=accept-new #{port_arg}#{@opts.host} \"#{escaped_cmd}\""
                if @executor
                    capture ? @executor.run(ssh_cmd) : @executor.runSystem(ssh_cmd, catch_err: catch_err)
                else
                    capture ? run(ssh_cmd) : runSystem(ssh_cmd, catch_err: catch_err)
                end
            end

            # Copy local files to remote destination using rsync over SSH
            # @param local_src [String] Local source file or directory
            # @param target_dest [String] Destination path on remote host
            # @param extra_args [Array<String>] Additional rsync CLI flags
            # @return [void]
            def copy_to_target(local_src, target_dest, extra_args = [])
                port_arg = (@opts.port && @opts.port.to_i != 22) ? "-e 'ssh -p #{@opts.port}' " : ""
                flags = extra_args.empty? ? "" : "#{extra_args.join(' ')} "
                cmd = "rsync -az --info=progress2 --checksum #{port_arg}#{flags}#{local_src} #{@opts.host}:#{target_dest}"
                run_local(cmd)
            end
        end

        # Deployment target implementation for local installations using sudo and direct copying/rsync
        class LocalTarget < Target
            # Low-level execution of a command on the local target, optionally elevated with sudo
            # @param cmd [String] Command to execute on local system
            # @param capture [Boolean] Whether to capture stdout
            # @param catch_err [Boolean] Whether to catch errors
            # @return [String, Integer] Output or exit code
            def exec_target(cmd, capture: false, catch_err: false)
                final_cmd = if @opts.sudo
                    escaped_cmd = cmd.gsub('"', '\"')
                    "sudo sh -c \"#{escaped_cmd}\""
                else
                    cmd
                end
                if @executor
                    capture ? @executor.run(final_cmd) : @executor.runSystem(final_cmd, catch_err: catch_err)
                else
                    capture ? run(final_cmd) : runSystem(final_cmd, catch_err: catch_err)
                end
            end

            # Copy local files to destination directory using rsync with optional sudo
            # @param local_src [String] Local source file or directory
            # @param target_dest [String] Destination path on local system
            # @param extra_args [Array<String>] Additional rsync CLI flags
            # @return [void]
            def copy_to_target(local_src, target_dest, extra_args = [])
                sudo_arg = @opts.sudo ? "--rsync-path='sudo rsync' " : ""
                flags = extra_args.empty? ? "" : "#{extra_args.join(' ')} "
                cmd = "rsync -az --info=progress2 --checksum #{sudo_arg}#{flags}#{local_src} #{target_dest}"
                run_local(cmd)
            end
        end

        # @!attribute [r] linux
        #   @return [Linux] Linux model instance
        attr_reader :linux

        # @!attribute [r] executor
        #   @return [Object, nil] Optional command executor
        attr_reader :executor

        # Initialize a new KernelDeployer instance
        # @param linux [Linux, nil] Linux model object
        # @param executor [Object, nil] Optional command executor
        def initialize(linux = nil, executor: nil)
            @linux = linux || Linux.new
            @executor = executor
        end

        # Create a Target instance from a TargetOpts configuration
        # @param target_opts [TargetOpts] Target configuration options
        # @param dry_run [Boolean] Whether to execute in dry-run mode
        # @return [Target] Instance of LocalTarget or RemoteTarget
        def create_target(target_opts, dry_run: false)
            Target.build(target_opts, dry_run: dry_run, executor: @executor)
        end

        # Resolve target configuration by target name or by matching active working branch
        # @param target_name [String, Symbol, nil] Explicit target name if provided
        # @param current_branch [String, nil] Current active git branch name
        # @param force [Boolean] Override branch mismatch error
        # @return [TargetOpts] Resolved TargetOpts object
        # @raise [TestTargetNotFoundError] If explicit target name is not found
        # @raise [NoTestTargetForBranchError] If no target matches the active branch
        # @raise [TargetBranchMismatchError] If explicit target branch conflicts with active branch
        def resolve_target(target_name = nil, current_branch = nil, force: false)
            target = KernelWork.config.find_test_target(target_name, current_branch)

            if target_name && target.nil?
                if target_name.to_s.include?("@") || target_name.to_s.include?(".") || %w[localhost local].include?(target_name.to_s)
                    target = TargetOpts.from_config(target_name.to_s, { host: target_name.to_s }, defaults: KernelWork.config.test_defaults)
                else
                    raise TestTargetNotFoundError.new(target_name)
                end
            end

            if target.nil?
                raise NoTestTargetForBranchError.new(current_branch || "unknown")
            end

            if target_name && target.branch && current_branch && target.branch.to_s != current_branch.to_s && !force
                raise TargetBranchMismatchError.new(target.branch, current_branch)
            end

            target
        end

        # Deploy, install, and test the built kernel on a target
        # @param target_opts [TargetOpts] Target configuration options
        # @param build_opts [LinuxBuildOpts] Kernel compilation build options
        # @param hot_module [String, nil] Local path to a single kernel module to hot reload
        # @param dry_run [Boolean] Whether to execute in dry run mode
        # @return [void]
        def deploy(target_opts, build_opts: LinuxBuildOpts.new, hot_module: nil, dry_run: false)
            target = create_target(target_opts, dry_run: dry_run)
            log(:INFO, "Preparing for kernel deployment to #{target_opts.host}...")

            # Hot reload single module if requested
            if hot_module
                target.hot_reload_module(hot_module)
                return
            end

            b_opts = build_opts || LinuxBuildOpts.new

            # Build kernel if out of date or image missing
            unless @linux.image_matches_head?(b_opts.arch)
                log(:INFO, "Built kernel is out of date") if File.exist?(@linux.kernel_image_path(b_opts.arch))
                log(:INFO, "Building kernel for deployment...")
                @linux.run_build(b_opts) unless dry_run
            end

            krel = @linux.kernel_release(b_opts.arch)
            kernel_img = @linux.kernel_image_path(b_opts.arch)

            # Install vmlinuz
            target.install_kernel(krel, kernel_img)

            # Prepare module staging directory
            mod_path = @linux.modules_staging_path(b_opts.arch, krel)
            unless File.directory?(mod_path) || dry_run
                log(:INFO, "Installing modules to local staging directory...")
                @linux.install_modules_to_staging(b_opts, strip: target_opts.strip_modules)
            end

            # Calculate modules to synchronize
            file_list = nil
            if target_opts.minimal_modules
                log(:INFO, "Fetching active modules from target to filter transfer...")
                active_mods = target.fetch_lsmod
                file_list = calculate_module_subset(
                    mod_path,
                    active_mods,
                    extra_modules: target_opts.extra_modules,
                    extra_subsets: b_opts.build_subset
                )
                log(:INFO, "Selected #{file_list.length} module files for upload")
            end

            # Install modules
            target.install_modules(krel, mod_path, file_list: file_list)

            # Target depmod and dracut
            target.depmod_and_dracut(krel, run_dracut: target_opts.dracut)

            # Boot target
            target.boot(krel)
        end

        # Calculate minimal module file list based on active modules and dependencies
        # @param staging_modules_dir [String] Path to local modules directory containing modules.dep
        # @param active_modules [Array<String>] Active module names from target
        # @param extra_modules [Array<String>] Additional module names to force include
        # @param extra_subsets [Array<String>] Additional subtree paths to include
        # @return [Array<String>] Relative file paths of required modules and metadata
        def calculate_module_subset(staging_modules_dir, active_modules, extra_modules: [], extra_subsets: [])
            dep_file = File.join(staging_modules_dir, "modules.dep")
            mod_map = {}

            if File.exist?(dep_file)
                File.readlines(dep_file).each do |line|
                    line = line.strip
                    next if line.empty? || line.start_with?("#")

                    parts = line.split(':')
                    ko_path = parts[0].strip
                    deps = parts[1] ? parts[1].strip.split(/\s+/) : []

                    base_name = File.basename(ko_path).sub(/\.ko(\.zst|\.xz|\.gz)?$/, '').tr('-', '_')
                    mod_map[base_name] = { path: ko_path, deps: deps }
                end
            end

            needed_files = Set.new
            queue = []

            # 1. Active modules from target
            (active_modules || []).each do |mod|
                norm = mod.tr('-', '_')
                queue << norm if mod_map.key?(norm)
            end

            # 2. Extra modules explicitly requested
            (extra_modules || []).each do |mod|
                norm = mod.tr('-', '_')
                queue << norm if mod_map.key?(norm)
            end

            # 3. Extra subtree paths requested
            (extra_subsets || []).each do |subset|
                clean_sub = subset.sub(/^\/+/, '').sub(/\/+$/, '')
                mod_map.each do |_name, info|
                    if info[:path].include?(clean_sub)
                        needed_files << info[:path]
                        info[:deps].each { |d| needed_files << d }
                    end
                end
            end

            # Transitive dependency expansion
            visited = Set.new
            until queue.empty?
                curr = queue.shift
                next if visited.include?(curr)

                visited << curr
                info = mod_map[curr]
                next unless info

                needed_files << info[:path]
                info[:deps].each do |dep_path|
                    needed_files << dep_path
                    dep_name = File.basename(dep_path).sub(/\.ko(\.zst|\.xz|\.gz)?$/, '').tr('-', '_')
                    queue << dep_name unless visited.include?(dep_name)
                end
            end

            # Always include core dependency and symbol metadata files if they exist
            metadata_files = %w[
                modules.dep
                modules.dep.bin
                modules.symbols
                modules.symbols.bin
                modules.alias
                modules.alias.bin
                modules.builtin
                modules.builtin.bin
                modules.builtin.modinfo
                modules.order
                modules.devname
                modules.softdep
            ]
            metadata_files.each do |meta|
                needed_files << meta if File.exist?(File.join(staging_modules_dir, meta))
            end

            needed_files.to_a.sort
        end
    end
end
