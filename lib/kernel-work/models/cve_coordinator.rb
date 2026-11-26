# frozen_string_literal: true

module KernelWork
    # Coordinates CVE lifecycle operations including Bugzilla synchronization,
    # comment parsing, cache reconciliation, and branch state transitions.
    class CveCoordinator < Common
        # @!attribute [w] tracker
        attr_writer :tracker
        # @!attribute [w] bugzilla
        attr_writer :bugzilla
        # @!attribute [w] kernel_source
        attr_writer :kernel_source

        # Initialize a new CveCoordinator instance
        # @param tracker [CveTracker, nil] CVE tracking database instance
        # @param bugzilla [BugzillaClient, nil] Bugzilla client instance
        # @param kernel_source [KernelSource, nil] KernelSource model instance
        def initialize(tracker: nil, bugzilla: nil, kernel_source: nil)
            @tracker = tracker
            @bugzilla = bugzilla
            @kernel_source = kernel_source
        end

        # Access the CVE tracker lazily
        # @return [CveTracker]
        def tracker
            @tracker ||= CveTracker.create(KernelWork.config.cve.to_h)
        end

        # Access the Bugzilla client lazily
        # @return [BugzillaClient]
        def bugzilla
            @bugzilla ||= BugzillaClient.new(KernelWork.config.cve.to_h)
        end

        # Access the KernelSource domain model lazily
        # @return [KernelSource, nil]
        def kernel_source
            @kernel_source ||= KernelSource.new rescue nil
        end

        # Fetch open CVE bugs assigned to the user from Bugzilla and reconcile cache
        # @param user [String, nil] Bugzilla user email
        # @param force [Boolean] Force re-fetching of all bugs
        # @param bz_list [Array<String>] Optional list of specific bugs to refresh
        # @return [Hash] Summary of fetched and updated counts
        # @raise [MissingArgumentError] If user email is missing
        def fetch(user = nil, force: false, bz_list: [])
            config = KernelWork.config.cve.to_h
            bz_user = user || config[:bugzilla_user]
            list = bz_list || []

            if bz_user.nil? || bz_user.empty?
                raise MissingArgumentError.new("Bugzilla user email")
            end

            log(:INFO, "Fetching bug list for #{bz_user} from Bugzilla...")
            params = {
                product: "SUSE Security Incidents",
                assigned_to: bz_user
            }

            res = bugzilla.request("bug", params)
            bugs = res["bugs"] || []

            resolved_statuses = %w[RESOLVED VERIFIED CLOSED]
            filtered_bugs = bugs.select do |bug|
                status = bug["status"].to_s.upcase
                !resolved_statuses.include?(status) && bug["summary"] =~ /CVE-\d{4}-\d+:\s+kernel:/i
            end

            # Identify and drop reassigned/resolved bugs from local cache
            fetched_ids = filtered_bugs.map { |bug| bug["id"].to_s }

            if force
                if list.empty?
                    log(:INFO, "Force option specified. Clearing tracking data...")
                    tracker.delete_all
                else
                    log(:INFO, "Force option specified. Clearing tracking data for bugs #{list.join(' ')}...")
                    list.each do |bz|
                        begin
                            cve = tracker.read_id(bz)
                            tracker.delete_bug(cve.bug_id)
                        rescue BugNotFoundError
                            # Ignore if not known
                        end
                    end
                end
            end

            local_bugs = tracker.read_all
            local_ids = local_bugs.map { |bug| bug[:bug_id].to_s }
            orphaned_ids = local_ids - fetched_ids
            unless orphaned_ids.empty?
                log(:INFO, "Dropping #{orphaned_ids.length} reassigned/resolved bug(s) from cache: #{orphaned_ids.join(', ')}")
                orphaned_ids.each { |bug_id| tracker.delete_bug(bug_id) }
            end

            if filtered_bugs.empty?
                log(:INFO, "No CVE bugs found for #{bz_user}.")
                return { fetched: 0, updated: 0, orphaned: orphaned_ids }
            end

            known_ids = local_ids - orphaned_ids
            bugs_to_fetch = filtered_bugs.reject { |bug| known_ids.include?(bug["id"].to_s) }

            log_str = "Found #{filtered_bugs.length} CVE bugs (#{known_ids.length} already known). "
            if bugs_to_fetch.empty?
                log(:INFO, log_str + "No new CVE bugs to fetch.")
                return { fetched: filtered_bugs.length, updated: 0, orphaned: orphaned_ids }
            else
                log(:INFO, log_str + "Fetching comments for #{bugs_to_fetch.length} bugs.")
            end

            updates_count = 0
            bugs_to_fetch.each do |bug|
                bug_id = bug["id"].to_s
                log(:INFO, "Fetching comments #{updates_count + 1}/#{bugs_to_fetch.length} for Bug ##{bug_id}...")
                comments_response = bugzilla.request("bug/#{bug_id}/comment")
                comments = comments_response.dig("bugs", bug_id, "comments") || []
                fix_info = parse_cve_comment(comments)

                if fix_info.nil?
                    log(:WARNING, "No matching security fix comment found in Bug ##{bug_id}")
                    next
                end

                # Prepare/merge with existing local data
                begin
                    existing_data = tracker.read_bug(bug_id)
                    branches = existing_data ? existing_data.branches : {}
                rescue BugNotFoundError
                    existing_data = nil
                    branches = {}
                end

                # Merge in target branches from parsed distros
                (fix_info[:distros] || []).each do |distro|
                    branch_name = distro[:branch].to_sym
                    branches[branch_name] ||= KernelWork::CVE::STATE_TODO
                end

                bug_data = KernelWork::CVE.new(
                    bug_id: bug_id,
                    cve: fix_info[:cve],
                    summary: bug["summary"],
                    fix_sha: fix_info[:mainstream_sha],
                    distros: fix_info[:distros],
                    branches: branches,
                    tracker: tracker
                )

                tracker.write_bug(bug_id, bug_data)
                updates_count += 1
            end

            log(:INFO, "Successfully updated #{updates_count} CVE record(s).")
            { fetched: filtered_bugs.length, updated: updates_count, orphaned: orphaned_ids }
        end

        # Refresh CVE tracking status for a target branch based on git commit history
        # @param branch [String, Symbol, nil] Branch name to refresh
        # @return [void]
        def refresh(branch = nil)
            ks = kernel_source
            return unless ks

            target_branch = branch || ks.branch
            all_cves = tracker.read_all.select do |cve|
                cve.get_status(target_branch) != nil
            end

            return if all_cves.empty?

            unpushed_commits = ks.runGit(ks.unpushed_commits_cmd).
                               split("\n").map { |line| line.split.first }
            unmerged_commits = ks.runGit(ks.unmerged_commits_cmd).
                               split("\n").map { |line| line.split.first }

            all_cves.each do |cve|
                status = cve.get_status(target_branch)
                next if status.nil?

                new_state = calculate_state(cve.fix_sha, unpushed_commits, unmerged_commits)
                set_status(cve, target_branch, new_state) if status != new_state
            end
        end

        # Calculate the new CVE state based on git commit status
        # @param sha [String, nil] The fix SHA from upstream
        # @param unpushed_commits [Array<String>] List of unpushed commits
        # @param unmerged_commits [Array<String>] List of unmerged commits
        # @return [String] Calculated CVE state
        def calculate_state(sha, unpushed_commits, unmerged_commits)
            ks = kernel_source
            k_sha = ks ? ks.get_suse_commit(sha) : nil

            if k_sha.nil?
                KernelWork::CVE::STATE_TODO
            elsif unpushed_commits.include?(k_sha)
                KernelWork::CVE::STATE_APPLIED
            elsif unmerged_commits.include?(k_sha)
                KernelWork::CVE::STATE_PUSHED
            else
                KernelWork::CVE::STATE_MERGED
            end
        end

        # Find all CVE bugs where all tracking branches are merged
        # @return [Array<CVE>] List of all-merged CVE objects
        def reassignable_cves
            tracker.read_all.select(&:all_merged?)
        end

        # Reassign a merged CVE bug in Bugzilla and remove from local tracker
        # @param cve_or_id [CVE, String] CVE object or bug ID
        # @param assignee [String] Assignee email
        # @param comment [String] Private comment message
        # @return [void]
        def reassign_cve(cve_or_id, assignee:, comment:)
            cve = cve_or_id.is_a?(CVE) ? cve_or_id : tracker.read_id(cve_or_id.to_s)
            bugzilla.update_bug(cve.bug_id, {
                assigned_to: assignee,
                comment: {
                    body: comment,
                    is_private: true
                }
            })
            tracker.delete_bug(cve.bug_id)
        end

        # Blacklist a specific CVE on a branch
        # @param bug_id [String] Bugzilla bug ID or CVE
        # @param ref [String] Reference reason or URL
        # @param branch [String, Symbol] Branch name
        # @return [void]
        def blacklist(bug_id, ref, branch)
            cve = tracker.read_id(bug_id)
            ks = kernel_source
            ks.runSystem("./scripts/cve_tools/blacklist-cve add #{cve.cve} #{branch} '#{ref}'") if ks
            set_status(cve, branch, KernelWork::CVE::STATE_BLACKLISTED)
        end

        # Atomically reload and update branch status for a CVE bug
        # @param cve_or_id [CVE, String] CVE object or bug ID
        # @param branch [String, Symbol] Branch name
        # @param status [String] New status string
        # @return [CVE] Reloaded and updated CVE object
        def set_status(cve_or_id, branch, status)
            norm_status = CVE.validate_state!(status)
            bug_id = cve_or_id.is_a?(CVE) ? cve_or_id.bug_id : cve_or_id.to_s
            cve = tracker.read_bug(bug_id)
            cve.branches[branch.to_sym] = norm_status
            tracker.write_bug(bug_id, cve)
            if cve_or_id.is_a?(CVE)
                cve_or_id.branches[branch.to_sym] = norm_status
            end
            log(:INFO, "Successfully updated status of Bug ##{bug_id} to '#{CVE.colour(norm_status)}'.")
            cve
        end

        # Parse Bugzilla comments to extract CVE metadata, mainstream SHA, and target distros
        # @param comments [Array<Hash>] Bug comments list
        # @return [Hash, nil] Extracted security fix metadata or nil
        def parse_cve_comment(comments)
            comments.reverse_each do |comment|
                text = comment["text"] || ""
                next if text !~ /Security fix for (CVE-\d{4}-\d+)\s+bsc#(\d+)/i

                cve = $1
                bug_id = $2

                mainstream_sha = nil
                if text =~ /Link:\s+\S+\/([0-9a-fA-F]+)/
                    mainstream_sha = $1
                end

                distros = []
                text.each_line do |line|
                    if line.strip =~ /^([A-Za-z0-9\-\.\/_]+):\s+(?:MANUAL|AUTO|\w+):\s+backport\s+([0-9a-fA-F]+)/
                        distros << {
                            branch: $1,
                            sha: $2
                        }
                    end
                end

                return {
                    cve: cve,
                    bug_id: bug_id,
                    mainstream_sha: mainstream_sha,
                    distros: distros
                } unless distros.empty?
            end
            nil
        end
    end
end
