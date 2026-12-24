require 'readline'

module KernelWork
    # Domain workflow service coordinating cross-repository operations between Linux and KernelSource
    class Workflow < Common
        # @!attribute [r] linux
        #   @return [Linux] Upstream Linux repository model
        attr_reader :linux

        # @!attribute [r] kernel_source
        #   @return [KernelSource] SUSE kernel-source repository model
        attr_reader :kernel_source

        # @!attribute [r] lore_series_resolver
        #   @return [LoreSeriesResolver]
        attr_reader :lore_series_resolver

        # Initialize a new Workflow service
        # @param linux [Linux] Upstream Linux repository model
        # @param kernel_source [KernelSource] SUSE kernel-source repository model
        # @param lore_series_resolver [LoreSeriesResolver, nil] Optional series resolver
        def initialize(linux:, kernel_source:, lore_series_resolver: nil)
            @linux = linux
            @kernel_source = kernel_source
            @lore_series_resolver = lore_series_resolver || LoreSeriesResolver.new(linux: @linux)
        end

        # Check if the commit exists in our branch (in base Linux history or backported to SUSE patch set)
        # @param commit [Commit, String] Commit or SHA to check
        # @return [Boolean] True if the commit is already present
        def has_commit?(commit)
            c = commit.is_a?(Commit) ? commit : Commit.new(commit.to_s, safe_sha: true)
            return true if @linux.is_ancestor?(c, "HEAD")
            return true if @kernel_source.commit_ids[c.f_sha] == true

            false
        end

        # Filter candidate commits against in-house patch set and base repository history
        # @param commits [Array<Commit>] List of candidate commits
        # @param include_shas [Array<String, Commit>] Commits to force include
        # @param exclude_shas [Array<String, Commit>] Commits to force exclude
        # @return [Array<Commit>] Filtered list of commits
        def filter_in_house(commits, include_shas: [], exclude_shas: [])
            inc = (include_shas || []).map { |x| x.is_a?(Commit) ? x.f_sha : x }
            exc = (exclude_shas || []).map { |x| x.is_a?(Commit) ? x.f_sha : x }

            commits.delete_if do |x|
                sha = x.f_sha
                next true if exc.include?(sha)
                next false if inc.include?(sha)
                has_commit?(x)
            end
        end

        # Reset Linux git branch and reapply all unmerged/refreshed patches from kernel-source
        # @param no_cache [Boolean] Force recomputation of virtual delta patches without using cached git-notes
        # @return [Integer] Exit code
        def apply_pending_patches(no_cache: false)
            @linux.runGit("am --abort", catch_err: true)
            @linux.runGitInteractive("reset --hard #{KernelWork.config.linux.remote}/#{@linux.branch}")

            patches = @kernel_source.gen_ordered_patchlist do |kern_sha|
                @linux.runGit("log -n1 --format='%H' --grep 'suse-commit: #{kern_sha}'").chomp
            end

            if patches.empty?
                log(:INFO, "No patches to apply")
                return 0
            end

            # --- Planning Phase ---
            revert_actions = []
            planned_actions = []

            patches.each do |p|
                if p.refreshed? && p.lin_sha && !p.lin_sha.empty?
                    cached_delta = nil
                    if !no_cache && p.new_blob_sha && !p.new_blob_sha.empty?
                        cached_delta = @kernel_source.get_refresh_note(p.new_blob_sha)
                    end

                    if cached_delta
                        log(:INFO, "Using cached delta for #{p.pname}")
                        p.type = :delta
                        p.delta_content = cached_delta
                        planned_actions << p
                        next
                    end

                    revert_clean = false
                    begin
                        @linux.runGit("revert --no-commit #{p.lin_sha}")
                        revert_clean = true
                    rescue StandardError
                        revert_clean = false
                    ensure
                        @linux.runGit("revert --abort", catch_err: true)
                    end

                    if revert_clean
                        log(:INFO, "Revert of #{p.lin_sha[0..11]} succeeds; using revert-and-reapply for #{p.pname}")
                        revert_actions << PendingPatch.new(type: :revert, lin_sha: p.lin_sha, pname: p.pname)
                        p.type = :apply
                        planned_actions << p
                    else
                        log(:INFO, "Revert of #{p.lin_sha[0..11]} failed/conflicted; generating virtual delta patch for #{p.pname}")
                        p.type = :delta

                        log(:INFO, "Computing scratch delta for #{p.pname}...")
                        delta = @linux.generate_scratch_delta(p.lin_sha, p.patch_path)
                        p.delta_content = delta
                        if p.new_blob_sha && !p.new_blob_sha.empty?
                            note_content = delta.strip.empty? ? "# EMPTY_DELTA" : delta
                            @kernel_source.set_refresh_note(p.new_blob_sha, note_content)
                        end
                        planned_actions << p
                    end
                else
                    p.type = :apply
                    planned_actions << p
                end
            end

            execution_list = revert_actions + planned_actions

            # --- Execution Phase ---
            am_list = []
            flush_am = lambda do
                if !am_list.empty?
                    @linux.runGitInteractive("am #{am_list.join(' ')}")
                    am_list.clear
                end
            end

            execution_list.each do |action|
                case action.type
                when :revert
                    flush_am.call
                    @linux.runGitInteractive("revert --no-edit #{action.lin_sha}")
                when :apply
                    am_list << action.patch_path
                when :delta
                    flush_am.call
                    if action.empty_delta?
                        log(:INFO, "Patch #{action.pname} has empty delta (references only); skipping")
                        next
                    end

                    log(:INFO, "Applying virtual delta patch for #{action.pname}")
                    tmp_delta = @linux.run("mktemp").chomp
                    begin
                        File.write(tmp_delta, "#{action.delta_content}\n")
                        res = @linux.runGitInteractive("apply -3 #{tmp_delta}", catch_err: true)
                        unless res
                            raise DeltaApplyError.new("Failed to apply delta patch for #{action.pname} on #{@linux.branch}")
                        end

                        subj = action.pname
                        if File.exist?(action.patch_path.to_s)
                            File.foreach(action.patch_path) do |line|
                                if line =~ /^Subject:\s*(?:\[[^\]]*\]\s*)?(.*)$/
                                    subj = $1.strip
                                    break
                                end
                            end
                        end

                        commit_msg_file = @linux.run("mktemp").chomp
                        begin
                            File.open(commit_msg_file, "w") do |f|
                                f.puts "Refresh: #{subj}"
                                f.puts ""
                                f.puts "Refresh #{action.pname} to match kernel-source #{action.kern_sha}"
                                f.puts ""
                                f.puts "Original-commit: #{action.lin_sha}" if action.lin_sha && !action.lin_sha.empty?
                                f.puts "suse-commit: #{action.kern_sha}" if action.kern_sha && !action.kern_sha.empty?
                            end
                            @linux.runGitInteractive("add -u")
                            @linux.runGitInteractive("commit -F #{commit_msg_file}")
                        ensure
                            @linux.run("rm -f #{commit_msg_file}")
                        end
                    ensure
                        @linux.run("rm -f #{tmp_delta}")
                    end
                end
            end
            flush_am.call

            0
        end

        # Run checkpatch and prompt user to fix them with the difftool if necessary
        # @param full_check [Boolean] Enable full checkpatch inspection
        # @return [void]
        def tune_last_patch(full_check: false)
            @linux.run("rm -f 0001*.patch")
            Commit.new("@", path: @linux.path).export_patch_file

            ret = 1
            while ret == 1
                begin
                    @kernel_source.checkpatch(full: full_check)
                    ret = 0
                rescue CheckPatchError
                    @kernel_source.meld_lastpatch(@linux.path)
                end
            end
        end

        # Orchestrate backporting a sequence of commits across Linux and KernelSource
        # @param commits [Array<Commit>] List of commits to backport
        # @param build_opts [LinuxBuildOpts] Build options object
        # @param tracker [CveTracker, nil] Optional CVE tracker to record status updates
        # @param skip_broken [Boolean] Automatically skip patches that fail to apply
        # @param yn_default [Symbol, nil] Default auto-reply (:yes or :no)
        # @param ref [String, nil] Reference string override
        # @param full_check [Boolean] Enable full checkpatch inspection
        # @param skip_unbackported [Boolean] Aoto-skip patches with Fixes tag that points to non-backported commits
        # @yieldparam commit [Commit] Current commit being processed
        # @yieldparam error [Exception, nil] Error encountered if any
        # @return [void]
        def backport_commits(commits, build_opts: LinuxBuildOpts.new,
                             tracker: nil,
                             skip_broken: false,
                             yn_default: nil,
                             ref: nil,
                             full_check: false,
                             skip_unbackported: false,
                             &block)
            b_opts = build_opts || LinuxBuildOpts.new

            while !commits.empty?
                commit = commits.first
                begin
                    log(:INFO, "# #{commits.length} commits left".grey)

                    begin
                        backport_single_commit(commit, skip_broken: skip_broken,
                                               yn_default: yn_default, ref: ref,
                                               full_check: full_check, skip_unbackported: skip_unbackported)
                        if b_opts.build
                            @linux.build_commit(commit, b_opts)
                        end
                        update_cve_status(commit, tracker: tracker) if tracker
                        yield(commit, nil) if block_given?
                    rescue SCPAlreadyApplied => e
                        update_cve_status(commit, tracker: tracker) if tracker
                        yield(commit, e) if block_given?
                    rescue SCPSkip, SCPNotApplied => e
                        yield(commit, e) if block_given?
                    rescue SCPQueueSeries => e
                        commits.shift
                        new_commits = (e.series + commits).uniq
                        commits.replace(new_commits)
                        log(:INFO, "# Queued series (#{e.series.length} patches). #{commits.length} commits now in queue.")
                        next
                    end

                    commits.shift
                rescue SCPAbort => e
                    log(:WARNING, "Aborted")
                    raise e
                rescue Interrupt
                    log(:WARNING, "Interrupted")
                    raise SCPAbort.new()
                end
            end
        end

        # Process a single commit through the backport workflow
        # @param commit [Commit] The commit to backport
        # @param skip_broken [Boolean] Automatically skip patches that fail to apply
        # @param yn_default [Symbol, nil] Default auto-reply (:yes or :no)
        # @param ref [String, nil] Reference string override
        # @param full_check [Boolean] Enable full checkpatch inspection
        # @param skip_unbackported [Boolean] Aoto-skip patches with Fixes tag that points to non-backported commits
        # @return [void]
        # @raise [ShaNotCommitError] If commit is not a Commit object
        # @raise [ShaNotFoundError] If commit is not found in repository
        # @raise [SCPAlreadyApplied] If patch is already in kernel-source
        # @raise [SCPNotApplied] If user rejects the commit
        # @raise [PatchExtractionError] If patch extraction fails in kernel-source
        # @raise [SCPQueueSeries] If user requests applying the whole series
        def backport_single_commit(commit,
                                   skip_broken: false,
                                   yn_default: nil,
                                   ref: nil,
                                   full_check: false,
                                   skip_unbackported: false)
            current_ref = ref
            rep = "t"
            raise ShaNotCommitError.new() if !commit.is_a?(KernelWork::Commit)

            begin
                desc = commit.desc.blue
            rescue ShaNotFoundError => e
                log(:ERROR, "'#{commit.sha}' does not seem to be a valid SHA in this repo")
                raise e
            end

            if @kernel_source.is_applied?(commit)
                log(:INFO, "Patch already applied in KERNEL_SOURCE_DIR: #{desc}")
                patch = Patch.new(@kernel_source, commit)
                patch.compute_ref(ref: current_ref)
                commit.patch = patch
                raise SCPAlreadyApplied.new()
            end

            log(:INFO, "Looking at #{desc.bold}")
            fixes = commit.fixes_shas
            if !fixes.empty?
                fixes_unbackported_only = true
                log(:INFO, "Patch fixes:")
                fixes.each do |f_sha|
                    fixes_commit = KernelWork::Commit.new(f_sha, path: @linux.path)
                    begin
                        f_desc = fixes_commit.desc
                        if has_commit?(fixes_commit)
                            log(:INFO, "  backported #{f_desc}")
                            fixes_unbackported_only = false
                        else
                            log(:WARNING, "  unbackported #{f_desc}")
                        end
                    rescue ShaNotFoundError
                        log(:WARNING, "  unknown sha #{f_sha}")
                        fixes_unbackported_only = false
                    end
                end
                if fixes_unbackported_only == true  && skip_unbackported == true then
                    log(:WARNING, "Skipping patch as it only fixes unbackported commits")
                    raise SCPSkip.new("Only fixes unbackported patches")
                end
            end

            series = @lore_series_resolver.resolve(commit)
            if !series.empty?
                log(:INFO, "Patch is part of a series:")
                series.each do |series_commit|
                    str = series_commit.desc
                    if commit.sha == series_commit.sha
                        str = series_commit.desc.blue.bold
                    elsif has_commit?(series_commit) == true
                        str = series_commit.desc.green
                    end
                    log(:INFO, "  #{str}")
                end
            end

            confirm_choices = ["y", "n", "?", "r"]
            confirm_msg = "pick commit '#{desc.bold}' up"
            usage = ["[y]es", "[n]o", "[?]show", "[r]ef set and apply"]
            if series.length > 1
                confirm_choices << "a"
                usage << "[a]pply series"
            end

            confirm_opts = { yn_default: yn_default }
            while rep != "y"
                rep = confirm(confirm_opts, confirm_msg,
                              ignore_default: false,
                              allowed_reps: confirm_choices,
                              usage: usage)
                case rep
                when "n"
                    break
                when "?"
                    @linux.runGitInteractive("show #{commit.sha}", catch_err: true)
                when "r"
                    user_ref = Readline.readline("Enter reference for this commit: ", true)
                    current_ref = user_ref if user_ref != nil
                    rep = "y"
                when "a"
                    raise SCPQueueSeries.new(series)
                end
            end

            raise SCPNotApplied.new() if rep != "y"

            @linux.cherry_pick_one(commit, skip_broken: skip_broken)

            begin
                @kernel_source.extract_single_patch(commit, ref: current_ref, yn_default: yn_default)
            rescue => _e
                @linux.runGitInteractive("reset --hard HEAD~1")
                raise PatchExtractionError.new("Failed to extract patch in KERNEL_SOURCE_DIR, reverted in LINUX_GIT")
            end

            tune_last_patch(full_check: full_check)
        end

        # Update the status of any tracked CVEs referenced by a commit to Applied
        # @param commit [Commit] The commit that was processed
        # @param tracker [CveTracker, nil] CVE tracker instance
        # @return [void]
        def update_cve_status(commit, tracker:)
            return unless tracker

            patch = commit.patch
            return unless patch && patch.ref

            patch.ref.scan(/(CVE-[0-9]+-[0-9]+)/) do |(cve_id)|
                begin
                    cve = tracker.read_cve(cve_id)
                    cve.set_status(@kernel_source.branch, CVE::STATE_APPLIED)
                rescue BugNotFoundError
                    # Not in our tracker pool, ignore
                end
            end
        end
    end
end
