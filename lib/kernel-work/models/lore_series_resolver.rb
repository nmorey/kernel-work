# frozen_string_literal: true

require 'cgi'
require 'open3'

module KernelWork
    # Discovers and resolves git patch series from public-inbox archives (lore.kernel.org)
    class LoreSeriesResolver < Common
        # Default user-agent header for lore HTTP queries
        HTTP_USER_AGENT = "kernel-work/1.0"

        # @!attribute [r] linux
        #   @return [Linux]
        attr_reader :linux

        # @!attribute [r] http_client
        #   @return [Object, nil]
        attr_reader :http_client

        # Initialize a new LoreSeriesResolver instance
        # @param linux [Linux, String, nil] Linux model object or repository path
        # @param http_client [Object, nil] Optional HTTP fetcher (defaults to curl)
        def initialize(linux: nil, http_client: nil)
            @linux = if linux.is_a?(Linux)
                         linux
                     elsif linux.is_a?(String)
                         Linux.new(linux)
                     else
                         Linux.new(KernelWork.config.linux_git)
                     end
            @http_client = http_client
            @cache = {}
        end

        # Class-level convenience resolution
        # @param commit [Commit] Source commit
        # @param linux [Linux, String, nil] Linux model or path
        # @param http_client [Object, nil] HTTP fetcher
        # @return [Array<Commit>] Resolved sibling commits in series order
        def self.resolve(commit, linux: nil, http_client: nil)
            new(linux: linux, http_client: http_client).resolve(commit)
        end

        # Extract lore/msgid Link: URLs from a commit message (class convenience)
        # @param commit [Commit]
        # @return [Array<String>]
        def self.lore_links(commit)
            new.lore_links(commit)
        end

        # Parse patch series commit metadata from public-inbox HTML
        # @param html [String, nil] Raw HTML content
        # @return [Array<Hash>] List of patch metadata hashes ordered by index
        def self.parse_series_html(html)
            return [] if html.nil? || html.empty?

            current_subject = nil
            if html =~ /Subject:\s*<a[^>]*id=t[^>]*>(.*?)<\/a>/m
                current_subject = CGI.unescapeHTML($1.strip)
            elsif html =~ /<title>(.*?)<\/title>/m
                title = CGI.unescapeHTML($1.strip)
                current_subject = title.sub(/\s+-\s+[^-]+$/, "")
            end

            current_msgid = nil
            if html =~ /Message-ID:\s*&lt;([^&>]+)&gt;/m
                current_msgid = $1.strip
            elsif html =~ /Message-ID:\s*<([^>]+)>/m
                current_msgid = $1.strip
            end

            idx, total, subj = nil, nil, nil
            if current_subject && current_subject =~ /\[[^\]]*?\b(\d+)\/(\d+)\b[^\]]*\]\s*(.*)$/
                idx = $1.to_i
                total = $2.to_i
                subj = $3.strip
            end

            return [] if total.nil? || total <= 1

            patches = {}
            if idx && idx > 0
                patches[idx] = { :idx => idx, :total => total, :subject => subj, :msgid => current_msgid }
            end

            html.scan(/<a\s+[^>]*href="([^"]+)"[^>]*>([^<]+)<\/a>/m) do |href, text|
                text = CGI.unescapeHTML(text.strip)
                if text =~ /\[[^\]]*?\b(\d+)\/(\d+)\b[^\]]*\]\s*(.*)$/
                    p_idx = $1.to_i
                    p_total = $2.to_i
                    p_subj = $3.strip
                    if p_total == total && p_idx > 0
                        p_msgid = href.sub(/^\.\.\//, "").sub(/\/$/, "").strip
                        p_msgid = nil if p_msgid.start_with?("#") || p_msgid.include?("?") || p_msgid.empty?
                        patches[p_idx] ||= { :idx => p_idx, :total => p_total, :subject => p_subj, :msgid => p_msgid }
                    end
                end
            end

            patches.keys.sort.map { |k| patches[k] }
        end

        # Resolve sibling commits in the patch series for a given commit
        # @param commit [Commit] Target commit
        # @return [Array<Commit>] List of resolved commit objects in series order
        def resolve(commit)
            return [] if commit.nil?
            return commit.series if commit.series

            sha_key = commit.f_sha
            return @cache[sha_key] if @cache.key?(sha_key)

            urls = lore_links(commit)
            return [] if urls.empty?

            target_ref = determine_target_ref(commit)
            ct = commit.commit_time
            time_filter = ct > 0 ? "--since=\"@#{ct - 30 * 86400}\" --until=\"@#{ct + 30 * 86400}\"" : ""

            resolved_series = []
            urls.each do |url|
                html = fetch_html(url)
                next if html.nil? || html.empty?

                parsed_entries = self.class.parse_series_html(html)
                next if parsed_entries.empty?

                commits = []
                latest_sha = nil
                parsed_entries.reverse_each do |entry|
                    if (entry[:msgid] && urls.any? { |l| l.include?(entry[:msgid]) }) ||
                       (commit.subject && entry[:subject] == commit.subject)
                        commits << commit
                        latest_sha = commit.f_sha if latest_sha.nil?
                        next
                    end

                    sibling = resolve_series_patch(entry, target_ref,
                                                   commit: commit,
                                                   latest_sha: latest_sha,
                                                   time_filter: time_filter)
                    if sibling
                        commits << sibling
                        latest_sha = sibling.f_sha if latest_sha.nil?
                    else
                        commit.log(:DEBUG, "Could not find commit in #{commit.path} for series patch #{entry[:idx]}/#{entry[:total]}: '#{entry[:subject]}'")
                    end
                end

                resolved_series = commits.reverse
                break unless resolved_series.empty?
            end

            # Cross-attach cached series array to all sibling commits in the series
            resolved_series.each do |c|
                c.series = resolved_series if c.is_a?(Commit)
                @cache[c.f_sha] = resolved_series
            end

            resolved_series
        end

        # Extract lore/msgid Link: URLs from a commit message
        # @param commit [Commit]
        # @return [Array<String>]
        def lore_links(commit)
            return commit.lore_links if commit.respond_to?(:lore_links)

            links = []
            begin
                commit.message.to_s.each_line do |line|
                    if line =~ /^\s*Link:\s*<?(https?:\/\/(?:patch\.msgid\.link|lore\.kernel\.org)[^\s>]+)>?/i
                        links << $1
                    end
                end
            rescue
            end
            links
        end

        private

        # Fetch HTML content for a URL via HTTP client or curl
        # @param url [String] URL to fetch
        # @return [String, nil] Response HTML or nil
        def fetch_html(url)
            if @http_client.respond_to?(:get)
                @http_client.get(url)
            elsif @http_client.respond_to?(:call)
                @http_client.call(url)
            else
                begin
                    stdout, _stderr, status = Open3.capture3("curl", "-sL", "-A", HTTP_USER_AGENT, url)
                    status.success? ? stdout : nil
                rescue
                    nil
                end
            end
        end

        # Determine target ref in git repo containing commit
        # @param commit [Commit]
        # @return [String]
        def determine_target_ref(commit)
            return "HEAD" if commit.sha.nil?

            return "origin/master" if commit.is_ancestor?("origin/master")
            return "master" if commit.is_ancestor?("master")

            if KernelWork.config.linux && KernelWork.config.linux.maintainer_branches
                KernelWork.config.linux.maintainer_branches.each do |br|
                    return br if commit.is_ancestor?(br)
                end
            end

            begin
                runner = commit || @linux
                branches = runner.runGit("branch -a --contains #{commit.sha}", silent_err: true, catch_err: true).
                           split("\n").map(&:strip)
                remote_br = branches.find { |b| b.start_with?("remotes/") && !b.include?("HEAD") }
                return remote_br.sub(%r{^remotes/}, '') if remote_br
                local_br = branches.find { |b| !b.start_with?("*") && !b.include?("detached") }
                return local_br if local_br
            rescue
            end

            "HEAD"
        end

        # Resolve an entry to a Commit in the repository
        # @param entry [Hash]
        # @param target_ref [String]
        # @param commit [Commit]
        # @param latest_sha [String, nil]
        # @param time_filter [String]
        # @return [Commit, nil]
        def resolve_series_patch(entry, target_ref, commit:, latest_sha: nil, time_filter: "")
            repo_path = commit.path || @linux.path
            runner = commit || @linux

            # 1. Message-ID search
            if entry[:msgid]
                search_cmd = "log #{time_filter} -n 1 --format=%H --grep=\"#{entry[:msgid]}\""
                if latest_sha
                    begin
                        sha = runner.runGit("#{search_cmd} #{latest_sha}")
                        return Commit.new(sha, subject: entry[:subject], path: repo_path, safe_sha: true) unless sha.empty?
                    rescue
                    end
                end
                begin
                    sha = runner.runGit("#{search_cmd} #{target_ref}")
                    return Commit.new(sha, subject: entry[:subject], path: repo_path, safe_sha: true) unless sha.empty?
                rescue
                end
            end

            # 2. Exact Subject search
            if entry[:subject]
                begin
                    clean_subj = entry[:subject].to_s.sub(/\A\[.*?\]\s*/, '').gsub('"', '').strip
                    output = runner.runGit("log #{target_ref} #{time_filter} -n 5 --no-merges --format=%H -F --grep=\"#{clean_subj}\"", catch_err: true)
                    shas = output.split("\n").map(&:strip).reject(&:empty?)
                    if shas.length == 1
                        return Commit.new(shas.first, subject: entry[:subject], path: repo_path, safe_sha: true)
                    elsif shas.length > 1
                        matched_sha = disambiguate_shas(shas, commit.author, repo_path)
                        return Commit.new(matched_sha, subject: entry[:subject], path: repo_path, safe_sha: true) if matched_sha
                    end
                rescue
                end
            end

            # 3. Neighborhood scan
            begin
                neighbor_sha = find_in_neighborhood(entry, target_ref, commit.author, runner, time_filter)
                return Commit.new(neighbor_sha, subject: entry[:subject], path: repo_path, safe_sha: true) if neighbor_sha
            rescue
            end

            nil
        end

        # Disambiguate multiple candidate SHAs using author match
        # @param shas [Array<String>]
        # @param self_author [String]
        # @param repo_path [String]
        # @return [String, nil]
        def disambiguate_shas(shas, self_author, repo_path)
            return nil if shas.nil? || shas.empty?
            begin
                shas.each do |cand|
                    cand_author = Commit.new(cand, path: repo_path).author
                    return cand if !self_author.empty? && cand_author == self_author
                end
            rescue
            end
            shas.first
        end

        # Search for a series commit around target_ref using author and date window
        # @param entry [Hash]
        # @param target_ref [String]
        # @param author [String]
        # @param runner [Object]
        # @param time_filter [String]
        # @return [String, nil]
        def find_in_neighborhood(entry, target_ref, author, runner, time_filter)
            clean_subj = entry[:subject].to_s.sub(/\A\[.*?\]\s*/, '').gsub('"', '').strip.downcase
            return nil if clean_subj.empty?

            author_arg = author.to_s.empty? ? "" : "--author=\"#{author}\""
            begin
                window = runner.runGit("log #{target_ref} #{time_filter} #{author_arg} --format=\"%H %s\" -n 50", catch_err: true)
                window.split("\n").each do |line|
                    line = line.strip
                    next if line.empty?
                    parts = line.split(" ", 2)
                    next if parts.length < 2
                    cand_sha = parts[0]
                    cand_subj = parts[1].downcase.strip
                    if cand_subj == clean_subj || cand_subj.include?(clean_subj) || clean_subj.include?(cand_subj)
                        return cand_sha
                    end
                end
            rescue
            end
            nil
        end
    end
end
