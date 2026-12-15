# frozen_string_literal: true

module KernelWork
    # Resolves commit, bug, and file references into ordered Commit domain entities.
    class CommitResolver < Common
        # @!attribute [r] linux_path
        #   @return [String] Path to the Linux git repository
        attr_reader :linux_path

        # Initialize a new CommitResolver instance
        # @param linux [Linux, String, nil] Linux model object or repository path
        # @param tracker [CveTracker, nil] CVE tracking database instance
        # @param series_resolver [LoreSeriesResolver, nil] Lore series resolver instance
        def initialize(linux: nil, tracker: nil, series_resolver: nil)
            @linux = linux if linux.respond_to?(:path)
            @linux_path = if linux.respond_to?(:path)
                              linux.path
                          elsif linux.is_a?(String)
                              linux
                          else
                              KernelWork.config.linux_git
                          end
            @tracker = tracker
            @series_resolver = series_resolver
        end

        # Access the CVE tracker lazily if not explicitly injected
        # @return [CveTracker, nil]
        def tracker
            @tracker ||= (CveTracker.create(KernelWork.config.cve.to_h) rescue nil)
        end

        # Access the Lore series resolver lazily if not explicitly injected
        # @return [LoreSeriesResolver]
        def series_resolver
            @series_resolver ||= LoreSeriesResolver.new(linux: @linux || @linux_path)
        end

        # Class-level convenience resolution
        # @param entries [Array, Object] References to resolve
        # @param linux [Linux, String, nil] Linux repository or path
        # @param tracker [CveTracker, nil] CVE tracker
        # @param file [String, nil] Optional file path
        # @param series_resolver [LoreSeriesResolver, nil] Lore series resolver
        # @param series_resolve [Boolean] Resolve patch series information
        # @param series_expand [Boolean] Expand commits into full series
        # @return [Array<Commit>] List of resolved Commit objects
        def self.resolve(entries, linux: nil, tracker: nil, file: nil, series_resolver: nil, series_resolve: false, series_expand: false)
            new(linux: linux, tracker: tracker, series_resolver: series_resolver).resolve(
                entries,
                file: file,
                series_resolve: series_resolve,
                series_expand: series_expand
            )
        end

        # Resolve commit, bug, and file references into an array of Commit objects
        # @param entries [Array, Object, nil] Mixed reference inputs
        # @param file [String, nil] Optional path to file containing references
        # @param series_resolve [Boolean] Resolve patch series information from Lore
        # @param series_expand [Boolean] Expand commits into full patch series
        # @return [Array<Commit>] Ordered list of resolved Commit objects
        # @raise [FileNotFoundError] If a specified file does not exist
        # @raise [BugNotFoundError] If a bug ID or CVE is unknown
        # @raise [FixShaNotFoundError] If a bug or CVE lacks a fix SHA
        def resolve(entries, file: nil, series_resolve: false, series_expand: false)
            items = []
            if entries.is_a?(Array)
                items.concat(entries)
            elsif !entries.nil?
                items << entries
            end

            if file && items.none? { |e| e.is_a?(Hash) && e[:type] == :file && e[:value] == file }
                items << { type: :file, value: file }
            end

            resolved = []
            items.each do |entry|
                if entry.is_a?(Commit)
                    resolved << entry
                elsif entry.is_a?(KernelWork::CVE)
                    resolved << resolve_cve(entry)
                elsif entry.is_a?(Hash)
                    case entry[:type]
                    when :sha
                        c = resolve_string(entry[:value])
                        resolved << c if c
                    when :bug
                        resolved << resolve_bug(entry[:value])
                    when :file
                        resolved.concat(resolve_file(entry[:value]))
                    end
                elsif entry.is_a?(String)
                    c = resolve_string(entry)
                    resolved << c if c
                end
            end

            if series_resolve || series_expand
                resolver = series_resolver
                expanded = []
                resolved.each do |commit|
                    series = resolver ? resolver.resolve(commit) : []
                    commit.series = series
                    if series_expand && series && !series.empty?
                        expanded.concat(series)
                    else
                        expanded << commit
                    end
                end
                resolved = expanded.uniq
            end

            resolved
        end

        # Resolve a single string line or token into a Commit object
        # @param str [String] String reference
        # @return [Commit, nil] Resolved commit or nil if empty/comment line
        def resolve_string(str)
            line = str.to_s.strip
            return nil if line.empty? || line.start_with?("#")

            if line =~ /^([0-9a-f]+)\s+#(.*)$/
                sha = $1
                subject = $2.strip
                return Commit.new(sha, subject: subject, path: @linux_path)
            end

            token = line.split(/\s+/).first
            if token =~ /^[0-9a-f]{40}$/i
                Commit.new(token, path: @linux_path)
            elsif token =~ /^CVE-\d+/i || token =~ /^bsc#\d+/i
                resolve_bug(token)
            elsif token =~ /^\d+$/
                begin
                    resolve_bug(token)
                rescue BugNotFoundError
                    Commit.new(token, path: @linux_path)
                end
            else
                Commit.new(token, path: @linux_path)
            end
        end

        # Read and resolve all references from a file
        # @param file_path [String] Path to file
        # @return [Array<Commit>] List of resolved Commit objects
        # @raise [FileNotFoundError] If file does not exist
        def resolve_file(file_path)
            raise FileNotFoundError.new(file_path) unless File.exist?(file_path)

            lines = File.readlines(file_path)
            resolve(lines)
        end

        # Resolve a CVE bug ID or reference into a Commit object
        # @param id [String] Bug ID or CVE identifier
        # @return [Commit] Resolved commit
        # @raise [BugNotFoundError] If bug is not found
        # @raise [FixShaNotFoundError] If bug has no fix SHA
        def resolve_bug(id)
            tr = tracker
            raise BugNotFoundError.new(id) unless tr

            cve = tr.read_id(id)
            resolve_cve(cve, fallback_id: id)
        end

        # Convert a CVE domain entity into a Commit object
        # @param cve [CVE] CVE entity
        # @param fallback_id [String, nil] Identifier to use in error message if fix_sha is missing
        # @return [Commit] Resolved commit
        # @raise [FixShaNotFoundError] If fix SHA is absent
        def resolve_cve(cve, fallback_id: nil)
            sha = cve.fix_sha
            if sha.nil? || sha.empty?
                raise FixShaNotFoundError.new(cve.bug_id || fallback_id || cve.cve)
            end

            c = Commit.new(sha, path: @linux_path)
            c.extra_desc = [cve.cve, cve.bug_id ? "bsc##{cve.bug_id}" : nil].compact.join(" ")
            c.data = cve
            c
        end
    end
end
