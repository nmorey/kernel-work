module KernelWork
    # Domain model representing commit filtering criteria for git logs and rev-lists
    class CommitFilter
        # @!attribute [rw] paths
        #   @return [Array<String>] List of subtree paths to monitor
        attr_accessor :paths

        # @!attribute [rw] exclude_paths
        #   @return [Array<String>] List of paths to exclude from monitoring
        attr_accessor :exclude_paths

        # @!attribute [rw] fixes
        #   @return [Boolean] If true, only include commits with Fixes: tags
        attr_accessor :fixes

        # @!attribute [rw] grep
        #   @return [String, nil] Keyword pattern to search in commit messages
        attr_accessor :grep

        # @!attribute [rw] author
        #   @return [String, nil] Author filter string
        attr_accessor :author

        # @!attribute [rw] skip_treewide
        #   @return [Boolean] If true, skip tree-wide commits
        attr_accessor :skip_treewide

        # Initialize a new CommitFilter instance
        # @param paths [Array<String>] Subtree paths to include
        # @param exclude_paths [Array<String>] Paths to exclude
        # @param fixes [Boolean] Only include commits with Fixes: tag
        # @param grep [String, nil] Message search pattern
        # @param author [String, nil] Commit author search string
        # @param skip_treewide [Boolean] Ignore tree-wide commits
        def initialize(paths: [], exclude_paths: [], fixes: false, grep: nil, author: nil, skip_treewide: false)
            @paths = paths ? paths.dup : []
            @exclude_paths = exclude_paths ? exclude_paths.dup : []
            @fixes = fixes || false
            @grep = grep
            @author = author
            @skip_treewide = skip_treewide || false
        end

        # Convert filter criteria to a Hash representation
        # @return [Hash{Symbol => Object}] Hash representation of filter settings
        def to_h
            {
                paths: @paths,
                exclude_paths: @exclude_paths,
                fixes: @fixes,
                grep: @grep,
                author: @author,
                skip_treewide: @skip_treewide
            }
        end

        # Create a CommitFilter instance from a Hash
        # @param hash [Hash, nil] Hash containing filter settings
        # @return [CommitFilter] New CommitFilter instance
        def self.from_h(hash)
            return new if hash.nil? || !hash.is_a?(Hash)

            new(
                paths: hash[:paths] || hash['paths'] || [],
                exclude_paths: hash[:exclude_paths] || hash['exclude_paths'] || [],
                fixes: hash[:fixes] || hash['fixes'] || false,
                grep: hash[:grep] || hash['grep'],
                author: hash[:author] || hash['author'],
                skip_treewide: hash[:skip_treewide] || hash['skip_treewide'] || false
            )
        end

        # Access filter attribute by symbol or string key
        # @param key [Symbol, String] Attribute key
        # @return [Object] Value of attribute
        def [](key)
            to_h[key.to_sym]
        end

        # Set filter attribute by symbol or string key
        # @param key [Symbol, String] Attribute key
        # @param val [Object] Value to set
        # @return [Object] Value set
        def []=(key, val)
            case key.to_sym
            when :paths then @paths = val
            when :exclude_paths then @exclude_paths = val
            when :fixes then @fixes = val
            when :grep then @grep = val
            when :author then @author = val
            when :skip_treewide then @skip_treewide = val
            end
        end

        # Dig into filter attributes like a Hash
        # @param keys [Array<Symbol, String>] Sequence of keys
        # @return [Object, nil]
        def dig(*keys)
            to_h.dig(*keys)
        end

        # Overlay another filter or hash onto this filter, returning a new merged CommitFilter
        # @param other [CommitFilter, Hash] Other filter or hash to overlay
        # @return [CommitFilter] Merged CommitFilter instance
        def overlay(other)
            other_filter = other.is_a?(CommitFilter) ? other : CommitFilter.from_h(other)
            CommitFilter.new(
                paths: (@paths + other_filter.paths).uniq,
                exclude_paths: (@exclude_paths + other_filter.exclude_paths).uniq,
                fixes: other_filter.fixes || @fixes,
                grep: other_filter.grep || @grep,
                author: other_filter.author || @author,
                skip_treewide: other_filter.skip_treewide || @skip_treewide
            )
        end

        # Generate formatted git pathspecs including exclude prefixes
        # @return [Array<String>] List of pathspecs
        def pathspecs
            args = []
            args.concat(@paths) unless @paths.empty?
            @exclude_paths.each do |p|
                if p.start_with?(":(exclude)")
                    args << "'#{p}'"
                else
                    args << "':(exclude)#{p}'"
                end
            end
            args
        end

        # Generate the complete git command pipeline string for rev-list and git log
        # @param ahead [String] Ahead reference
        # @param trailing [String] Trailing reference
        # @return [String] Full git command string
        def git_command(ahead, trailing)
            rev_list_opts = ["rev-list", "--no-merges"]
            log_opts = ["|", "git", "log", "--stdin", "--no-walk", "--format=oneline"]
            log_opts << "--grep='Fixes:'" if @fixes
            log_opts << "--grep='#{@grep}'" if @grep
            log_opts << "--author='#{@author}'" if @author

            rev_list_opts << "#{ahead} ^#{trailing}"

            ps = pathspecs
            unless ps.empty?
                rev_list_opts << "--"
                rev_list_opts << ps.join(" ")
            end

            (rev_list_opts + log_opts).join(" ")
        end

        # Apply in-memory post-filters to raw git log lines
        # @param patches [Array<String>] Raw oneline git log entries
        # @return [Array<String>] Filtered list of git log entries
        def post_filter(patches)
            entries = patches.dup
            if @skip_treewide
                entries.delete_if { |x| x =~ /(tree|kernel)-?wide/ }
            end
            entries
        end

        # Execute the commit filter against git repository through a runner
        # @param ahead [String] Ahead reference
        # @param trailing [String] Trailing reference
        # @param runner [Object] Git execution runner responding to runGit and log
        # @yieldparam commit [Commit] Each filtered Commit object
        # @yieldparam idx [Integer] Current 0-based index
        # @yieldparam total [Integer] Total number of matching commits
        # @return [Array<Commit>] List of filtered commits
        # @raise [ArgumentError] If runner is not provided
        def filter_commits(ahead, trailing, runner, &block)
            raise ArgumentError, "runner must be provided to filter_commits" if runner.nil?

            cmd = git_command(ahead, trailing)
            raw_output = runner.runGit(cmd)
            patches = post_filter(raw_output.split("\n"))

            n_patches = patches.length
            idx = 0
            repo_path = runner.respond_to?(:path) ? runner.path : nil

            list = patches.map do |x|
                if runner.respond_to?(:log) && (idx % 10) == 0
                    runner.log(:PROGRESS, "Checking patches in #{ahead} ^#{trailing} (#{idx}/#{n_patches})")
                end
                x =~ /^([0-9a-f]*) (.*)$/
                commit = Commit.new($1, subject: $2, safe_sha: true, path: repo_path)
                yield(commit, idx, n_patches) if block_given?
                idx += 1
                commit
            end

            if runner.respond_to?(:log)
                runner.log(:INFO, "Checking patches in #{ahead} ^#{trailing} (#{n_patches}/#{n_patches})")
            end
            list
        end
    end
end
