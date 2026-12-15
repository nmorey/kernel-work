require_relative 'test_helper'

puts "Running Apply Pending, Virtual Delta Patch, and Refresh Cache unit tests..."

# Test Case 1: PendingPatch model API
pp_new = KernelWork::PendingPatch.new(
  type: :new,
  pname: "patches.suse/patch-new.patch",
  patch_path: "/path/to/patch-new.patch",
  order_index: 0
)
raise "PendingPatch#new? failed" unless pp_new.new?
raise "PendingPatch#refreshed? should be false" if pp_new.refreshed?
raise "PendingPatch#revert? should be false" if pp_new.revert?
raise "PendingPatch#apply? should be false" if pp_new.apply?
raise "PendingPatch#delta? should be false" if pp_new.delta?
raise "PendingPatch#empty_delta? should be true when nil" unless pp_new.empty_delta?

pp_ref = KernelWork::PendingPatch.new(
  type: :refreshed,
  pname: "patches.suse/patch-ref.patch",
  patch_path: "/path/to/patch-ref.patch",
  order_index: 1,
  lin_sha: "1234567890abcdef",
  kern_sha: "fedcba0987654321",
  delta_content: "diff --git a/f b/f\n"
)
raise "PendingPatch#refreshed? failed" unless pp_ref.refreshed?
raise "PendingPatch#empty_delta? should be false" if pp_ref.empty_delta?

pp_empty = KernelWork::PendingPatch.new(
  type: :delta,
  delta_content: "# EMPTY_DELTA\n"
)
raise "PendingPatch#empty_delta? failed for # EMPTY_DELTA" unless pp_empty.empty_delta?

puts "Test Case 1 (PendingPatch Model API) Passed"

# Test Case 2: KernelSource Refresh Notes (git-notes cache)
TestHelper.with_test_repos do |env|
  ks = env[:kernel_source]
  ks_dir = env[:ks_dir]

  # Create a dummy blob in kernel-source
  blob_sha = TestHelper.run_git(ks_dir, "hash-object -w series.conf").strip

  # Initially, note should be nil
  raise "Expected no note initially" unless ks.get_refresh_note(blob_sha).nil?

  # Set a note
  ks.set_refresh_note(blob_sha, "diff --git a/foo b/foo\n+line\n")
  retrieved = ks.get_refresh_note(blob_sha)
  raise "Expected cached note, got: #{retrieved.inspect}" unless retrieved =~ /\+line/

  # Overwrite with empty delta
  ks.set_refresh_note(blob_sha, "# EMPTY_DELTA")
  raise "Expected # EMPTY_DELTA" unless ks.get_refresh_note(blob_sha) == "# EMPTY_DELTA"

  puts "Test Case 2 (KernelSource Git-Notes Cache) Passed"
end

# Test Case 3: Linux#generate_scratch_delta
TestHelper.with_test_repos do |env|
  linux = env[:linux]
  linux_dir = env[:linux_dir]

  # 1. Base commit modifying file.c
  File.write(File.join(linux_dir, "file.c"), "int a = 1;\nint b = 2;\n")
  TestHelper.run_git(linux_dir, "add file.c")
  TestHelper.run_git(linux_dir, "commit -m 'Base file.c'")
  c_parent = TestHelper.run_git(linux_dir, "rev-parse HEAD").strip

  # 2. Patch commit in Linux (lin_sha)
  File.write(File.join(linux_dir, "file.c"), "int a = 1;\nint b = 20;\nint c = 3;\n")
  TestHelper.run_git(linux_dir, "commit -am 'Apply patch1'")
  lin_sha = TestHelper.run_git(linux_dir, "rev-parse HEAD").strip

  # 3. Create refreshed patch file: changes b=20 to b=25 and adds d=4
  patch_content = <<~PATCH
    From: Test <test@example.com>
    Subject: [PATCH] Refreshed patch1

    --- a/file.c
    +++ b/file.c
    @@ -1,2 +1,4 @@
     int a = 1;
    -int b = 2;
    +int b = 25;
    +int c = 3;
    +int d = 4;
  PATCH
  tmp_patch = File.join(linux_dir, "patch1_refreshed.patch")
  File.write(tmp_patch, patch_content)

  # Generate scratch delta between lin_sha and state after applying patch1_refreshed
  delta = linux.generate_scratch_delta(lin_sha, tmp_patch)
  raise "Expected delta to contain -int b = 20;, got:\n#{delta}" unless delta.include?("-int b = 20;")
  raise "Expected delta to contain +int b = 25;, got:\n#{delta}" unless delta.include?("+int b = 25;")
  raise "Expected delta to contain +int d = 4;, got:\n#{delta}" unless delta.include?("+int d = 4;")

  # Ensure working directory was untouched
  status = TestHelper.run_git(linux_dir, "status --porcelain").strip
  status_lines = status.lines.reject { |l| l.include?("patch1_refreshed.patch") }
  raise "Expected clean working tree, got:\n#{status_lines.join}" unless status_lines.empty?

  # Test error handling when apply fails
  broken_patch = File.join(linux_dir, "broken.patch")
  File.write(broken_patch, "broken diff content\n")
  err_raised = false
  begin
    linux.generate_scratch_delta(lin_sha, broken_patch)
  rescue KernelWork::PatchRefreshError
    err_raised = true
  end
  raise "Expected PatchRefreshError on broken patch" unless err_raised

  puts "Test Case 3 (Linux#generate_scratch_delta) Passed"
end

# Test Case 4: Workflow#apply_pending_patches with clean revert-and-reapply
TestHelper.with_test_repos do |env|
  linux = env[:linux]
  ks = env[:kernel_source]
  wf = env[:workflow]
  linux_dir = env[:linux_dir]
  ks_dir = env[:ks_dir]

  # Setup remotes
  TestHelper.run_git(linux_dir, "remote add SUSE #{linux_dir}")
  TestHelper.run_git(ks_dir, "remote add origin #{ks_dir}")

  # Base commit in Linux and KS
  File.write(File.join(linux_dir, "target.c"), "int x = 1;\n")
  TestHelper.run_git(linux_dir, "add target.c")
  TestHelper.run_git(linux_dir, "commit -m 'Base target.c'")
  TestHelper.run_git(linux_dir, "push SUSE master")

  # Step 1: Add a patch to kernel-source and commit
  patch1_content = <<~PATCH
    From: Developer <dev@example.com>
    Subject: [PATCH] Add feature X
    Git-commit: 0000000000000000000000000000000000000000
    Patch-mainline: v6.4
    References: bsc#123456

    ---
     target.c | 1 +
     1 file changed, 1 insertion(+)

    --- a/target.c
    +++ b/target.c
    @@ -1,1 +1,2 @@
     int x = 1;
    +int y = 2;
  PATCH
  p1_path = File.join(ks_dir, "patches.suse", "feature-x.patch")
  File.write(p1_path, patch1_content)
  File.write(File.join(ks_dir, "series.conf"), "\tpatches.suse/feature-x.patch\n")
  TestHelper.run_git(ks_dir, "add .")
  TestHelper.run_git(ks_dir, "commit -m 'Add feature-x'")
  ks_c1 = TestHelper.run_git(ks_dir, "rev-parse HEAD").strip
  TestHelper.run_git(ks_dir, "push origin master")

  # Apply patch1 in linux tree
  TestHelper.run_git(linux_dir, "am #{p1_path}")
  # Append suse-commit tag to the commit message
  TestHelper.run_git(linux_dir, "commit --amend -m 'Add feature X\n\nsuse-commit: #{ks_c1}'")
  TestHelper.run_git(linux_dir, "push SUSE master")

  # Step 2: Now refresh feature-x in kernel-source (change y=2 to y=20)
  refreshed_patch = patch1_content.gsub("int y = 2;", "int y = 20;")
  File.write(p1_path, refreshed_patch)
  TestHelper.run_git(ks_dir, "commit -am 'Refresh feature-x'")

  # Step 3: Run apply_pending_patches
  # Since no intervening commits exist, revert of lin_sha succeeds cleanly.
  # Strategy should be revert_and_reapply.
  wf.apply_pending_patches

  # Verify target.c now has y = 20
  target_content = File.read(File.join(linux_dir, "target.c"))
  raise "Expected y = 20 in target.c, got:\n#{target_content}" unless target_content.include?("int y = 20;")

  puts "Test Case 4 (apply_pending with clean revert-and-reapply) Passed"
end

# Test Case 5: Workflow#apply_pending_patches with conflicting revert -> Virtual Delta Patch
TestHelper.with_test_repos do |env|
  linux = env[:linux]
  ks = env[:kernel_source]
  wf = env[:workflow]
  linux_dir = env[:linux_dir]
  ks_dir = env[:ks_dir]

  # Setup remotes
  TestHelper.run_git(linux_dir, "remote add SUSE #{linux_dir}")
  TestHelper.run_git(ks_dir, "remote add origin #{ks_dir}")

  # Base commit with two files: fileA.c and fileB.c
  File.write(File.join(linux_dir, "fileA.c"), "int helper(void) { return 1; }\n")
  File.write(File.join(linux_dir, "fileB.c"), "int target(void) {\n    int b = 2;\n    return b;\n}\n")
  TestHelper.run_git(linux_dir, "add fileA.c fileB.c")
  TestHelper.run_git(linux_dir, "commit -m 'Base fileA and fileB'")
  TestHelper.run_git(linux_dir, "push SUSE master")

  # Step 1: Add patch to kernel-source modifying both fileA and fileB
  patch_content = <<~PATCH
    From: Developer <dev@example.com>
    Subject: [PATCH] Feature Foo Multi
    Git-commit: 0000000000000000000000000000000000000000
    Patch-mainline: v6.4
    References: bsc#999999

    ---
     fileA.c | 3 +++
     fileB.c | 2 +-
     2 files changed, 4 insertions(+), 1 deletion(-)

    --- a/fileA.c
    +++ b/fileA.c
    @@ -1,1 +1,4 @@
     int helper(void) { return 1; }
    +int new_helper(void) {
    +    return 10;
    +}
    --- a/fileB.c
    +++ b/fileB.c
    @@ -1,3 +1,3 @@
     int target(void) {
    -    int b = 2;
    +    int b = 20;
         return b;
     }
  PATCH
  p_path = File.join(ks_dir, "patches.suse", "feature-foo.patch")
  File.write(p_path, patch_content)
  File.write(File.join(ks_dir, "series.conf"), "\tpatches.suse/feature-foo.patch\n")
  TestHelper.run_git(ks_dir, "add .")
  TestHelper.run_git(ks_dir, "commit -m 'Add feature-foo'")
  ks_c1 = TestHelper.run_git(ks_dir, "rev-parse HEAD").strip
  TestHelper.run_git(ks_dir, "push origin master")

  # Apply patch in linux tree
  TestHelper.run_git(linux_dir, "am #{p_path}")
  TestHelper.run_git(linux_dir, "commit --amend -m 'Feature Foo Multi\n\nsuse-commit: #{ks_c1}'")

  # Step 2: Add intervening commits in Linux modifying fileA.c heavily
  # This makes direct git revert of lin_sha conflict in fileA.c!
  File.write(File.join(linux_dir, "fileA.c"), "int helper(void) { return 1; }\nint new_helper(void) {\n    return 999; /* modified in intervening commit */\n}\nint extra_helper(void) { return 2; }\n")
  TestHelper.run_git(linux_dir, "commit -am 'Intervening commit heavily modifying fileA.c'")
  TestHelper.run_git(linux_dir, "push SUSE master")

  # Step 3: Refresh patch in kernel-source:
  # The author only refreshed fileB.c (change b=20 to b=25 and add extra=99).
  # fileA.c is left as it was in the original patch.
  refreshed = <<~PATCH
    From: Developer <dev@example.com>
    Subject: [PATCH] Feature Foo Multi
    Git-commit: 0000000000000000000000000000000000000000
    Patch-mainline: v6.4
    References: bsc#999999

    ---
     fileA.c | 3 +++
     fileB.c | 3 ++-
     2 files changed, 5 insertions(+), 1 deletion(-)

    --- a/fileA.c
    +++ b/fileA.c
    @@ -1,1 +1,4 @@
     int helper(void) { return 1; }
    +int new_helper(void) {
    +    return 10;
    +}
    --- a/fileB.c
    +++ b/fileB.c
    @@ -1,3 +1,4 @@
     int target(void) {
    -    int b = 2;
    +    int b = 25;
    +    int extra = 99;
         return b;
     }
  PATCH
  File.write(p_path, refreshed)
  TestHelper.run_git(ks_dir, "commit -am 'Refresh feature-foo'")

  # Step 4: Run apply_pending_patches
  # Direct revert of lin_sha will fail/conflict because of fileA.c.
  # Strategy must be :delta. The delta patch will ONLY touch fileB.c and will apply cleanly!
  wf.apply_pending_patches

  # Verify fileB.c has b = 25 and extra = 99
  final_b = File.read(File.join(linux_dir, "fileB.c"))
  raise "Expected b = 25 in fileB.c, got:\n#{final_b}" unless final_b.include?("int b = 25;")
  raise "Expected extra = 99 in fileB.c, got:\n#{final_b}" unless final_b.include?("int extra = 99;")

  # Verify fileA.c kept its intervening modifications
  final_a = File.read(File.join(linux_dir, "fileA.c"))
  raise "Expected fileA.c intervening changes preserved, got:\n#{final_a}" unless final_a.include?("999")

  # Verify git log has Refresh commit
  last_commit = TestHelper.run_git(linux_dir, "log -1 --pretty=%B")
  raise "Expected Refresh commit, got:\n#{last_commit}" unless last_commit.include?("Refresh: Feature Foo Multi")

  # Step 5: Test caching - run apply_pending_patches again
  # Should hit git-notes cache cleanly
  wf.apply_pending_patches
  final_b_cached = File.read(File.join(linux_dir, "fileB.c"))
  raise "Expected b = 25 after cached run, got:\n#{final_b_cached}" unless final_b_cached.include?("int b = 25;")

  puts "Test Case 5 (apply_pending with conflicting revert -> Virtual Delta Patch & Notes Cache) Passed"
end

# Test Case 6: CLI::Kernel --no-cache option parsing
opts = {}
parser = OptionParser.new
KernelWork::CLI::Kernel.set_opts(:apply_pending, parser, opts)
parser.parse!(["--no-cache"])
raise "Expected opts[:no_cache] to be true" unless opts[:no_cache] == true

puts "Test Case 6 (CLI Option --no-cache) Passed"

puts "All Apply Pending and Virtual Delta Patch tests passed successfully!"
