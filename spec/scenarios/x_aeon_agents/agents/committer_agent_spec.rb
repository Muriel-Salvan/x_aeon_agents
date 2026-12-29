require 'git'
require_relative 'shared_examples/common_behavior'

describe XAeonAgents::Agents::CommitterAgent do
  before do
    stub_agent_run(
      agent_classes: [XAeonAgents::Agents::GitDiffInterpreterAgent],
      stub_handler: lambda { |agent, **kwargs|
        case agent
        when XAeonAgents::Agents::GitDiffInterpreterAgent
          {
            one_line_summary: "1-line summary of diff from #{kwargs[:git_ref_base]}",
            change_intent: "Change intent of the diff from #{kwargs[:git_ref_base]}"
          }
        else
          {}
        end
      },
      agent_stub_block: lambda { |agent|
        allow(agent).to receive(:diff_interpreter_agent) do
          instance_double(XAeonAgents::Agents::DiffInterpreterAgent, full_name: 'Test Agent')
        end
      }
    )
    # Stub the review file opening and $stdin.gets to avoid interactive prompts during tests
    stub_review_content
  end

  it_behaves_like 'an agent with common behavior', described_class

  context 'when the interactive mode is disabled' do
    it 'accepts the generated commit comment without reviewing it' do
      XAeonAgents::Config.interactive = false
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        File.write('test.txt', "modified\n")
        `git add test.txt`
        described_class.new(session_id: nil, stage: :if_empty).run
        git_log = Git.open(Dir.pwd).log.execute
        expect(git_log.count).to eq(2)
        expect_commit(
          git_log.first,
          <<~EO_COMMIT,
            1-line summary of diff from cached

            Change intent of the diff from cached

            Co-authored by X-Aeon AI Agents:
            * Test Agent
          EO_COMMIT
          <<~EO_PATCH
            diff --git a/test.txt b/test.txt
            index git_short_hash..git_short_hash git_file_mode
            --- a/test.txt
            +++ b/test.txt
            @@ -1 +1 @@
            -original
            +modified
          EO_PATCH
        )
        expect(opened_review_files).to be_empty
      end
    end
  end

  context 'when there are no changes' do
    it 'does not create a commit' do
      with_git_workspace(files: { 'test.txt' => "content\n" }) do
        described_class.new(session_id: nil, stage: :if_empty).run
        expect(Git.open(Dir.pwd).log.execute.count).to eq(1) # Only the initial commit
      end
    end
  end

  context 'when changes are staged' do
    it 'creates a commit with the staged changes' do
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        File.write('test.txt', "modified\n")
        `git add test.txt`
        described_class.new(session_id: nil, stage: :if_empty).run
        git_log = Git.open(Dir.pwd).log.execute
        expect(git_log.count).to eq(2)
        expect_commit(
          git_log.first,
          <<~EO_COMMIT,
            1-line summary of diff from cached

            Change intent of the diff from cached

            Co-authored by X-Aeon AI Agents:
            * Test Agent
          EO_COMMIT
          <<~EO_PATCH
            diff --git a/test.txt b/test.txt
            index git_short_hash..git_short_hash git_file_mode
            --- a/test.txt
            +++ b/test.txt
            @@ -1 +1 @@
            -original
            +modified
          EO_PATCH
        )
        expect(opened_review_files.size).to eq(1)
        expect(normalize_git_ids(reviewed_content)).to eq <<~EO_REVIEW
          1-line summary of diff from cached

          Change intent of the diff from cached

          Co-authored by X-Aeon AI Agents:
          * Test Agent
        EO_REVIEW
      end
    end

    it 'uses the content after user modifications to the review file' do
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        File.write('test.txt', "modified\n")
        `git add test.txt`
        stub_review_content do |file_path|
          File.write(file_path, <<~EO_CONTENT.chomp)
            Custom commit message

            Edited by user

            #{File.read(file_path)}
          EO_CONTENT
        end
        described_class.new(session_id: nil, stage: :if_empty).run
        git_log = Git.open(Dir.pwd).log.execute
        expect(git_log.count).to eq(2)
        expect_commit(
          git_log.first,
          <<~EO_COMMIT,
            Custom commit message

            Edited by user

            1-line summary of diff from cached

            Change intent of the diff from cached

            Co-authored by X-Aeon AI Agents:
            * Test Agent
          EO_COMMIT
          <<~EO_PATCH
            diff --git a/test.txt b/test.txt
            index git_short_hash..git_short_hash git_file_mode
            --- a/test.txt
            +++ b/test.txt
            @@ -1 +1 @@
            -original
            +modified
          EO_PATCH
        )
      end
    end
  end

  context 'when changes are not staged' do
    it 'stages all files and creates a commit' do
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        File.write('test.txt', "modified\n")
        described_class.new(session_id: nil, stage: :if_empty).run
        git_log = Git.open(Dir.pwd).log.execute
        expect(git_log.count).to eq(2)
        expect_commit(
          git_log.first,
          <<~EO_COMMIT,
            1-line summary of diff from cached

            Change intent of the diff from cached

            Co-authored by X-Aeon AI Agents:
            * Test Agent
          EO_COMMIT
          <<~EO_PATCH
            diff --git a/test.txt b/test.txt
            index git_short_hash..git_short_hash git_file_mode
            --- a/test.txt
            +++ b/test.txt
            @@ -1 +1 @@
            -original
            +modified
          EO_PATCH
        )
        expect(opened_review_files.size).to eq(1)
        expect(normalize_git_ids(reviewed_content)).to eq <<~EO_REVIEW
          1-line summary of diff from cached

          Change intent of the diff from cached

          Co-authored by X-Aeon AI Agents:
          * Test Agent
        EO_REVIEW
      end
    end
  end

  context 'when part of changes are staged and others not' do
    it 'commits only the staged changes' do
      with_git_workspace(files: { 'file1.txt' => "original1\n", 'file2.txt' => "original2\n" }) do
        File.write('file1.txt', "modified1\n")
        File.write('file2.txt', "modified2\n")
        `git add file1.txt`
        described_class.new(session_id: nil, stage: :if_empty).run
        git_log = Git.open(Dir.pwd).log.execute
        expect(git_log.count).to eq(2)
        # The commit should only contain file1.txt (staged)
        expect_commit(
          git_log.first,
          <<~EO_COMMIT,
            1-line summary of diff from cached

            Change intent of the diff from cached

            Co-authored by X-Aeon AI Agents:
            * Test Agent
          EO_COMMIT
          <<~EO_PATCH
            diff --git a/file1.txt b/file1.txt
            index git_short_hash..git_short_hash git_file_mode
            --- a/file1.txt
            +++ b/file1.txt
            @@ -1 +1 @@
            -original1
            +modified1
          EO_PATCH
        )
        expect(opened_review_files.size).to eq(1)
        expect(normalize_git_ids(reviewed_content)).to eq <<~EO_REVIEW
          1-line summary of diff from cached

          Change intent of the diff from cached

          Co-authored by X-Aeon AI Agents:
          * Test Agent
        EO_REVIEW
      end
    end
  end

  context 'when there are new untracked files' do
    it 'stages and commits the new files' do
      with_git_workspace(files: { 'existing.txt' => "existing\n" }) do
        File.write('new_file.txt', "new content\n")
        described_class.new(session_id: nil, stage: :if_empty).run
        git_log = Git.open(Dir.pwd).log.execute
        expect(git_log.count).to eq(2)
        expect_commit(
          git_log.first,
          <<~EO_COMMIT,
            1-line summary of diff from cached

            Change intent of the diff from cached

            Co-authored by X-Aeon AI Agents:
            * Test Agent
          EO_COMMIT
          <<~EO_PATCH
            diff --git a/new_file.txt b/new_file.txt
            new file mode git_file_mode
            index git_short_hash..git_short_hash
            --- /dev/null
            +++ b/new_file.txt
            @@ -0,0 +1 @@
            +new content
          EO_PATCH
        )
        expect(opened_review_files.size).to eq(1)
        expect(normalize_git_ids(reviewed_content)).to eq <<~EO_REVIEW
          1-line summary of diff from cached

          Change intent of the diff from cached

          Co-authored by X-Aeon AI Agents:
          * Test Agent
        EO_REVIEW
      end
    end
  end

  context 'with explicit staging strategies' do
    context 'when --stage all is used' do
      it 'stages all changes (even partially staged) and commits everything' do
        with_git_workspace(files: { 'file1.txt' => "original1\n", 'file2.txt' => "original2\n" }) do
          File.write('file1.txt', "modified1\n")
          File.write('file2.txt', "modified2\n")
          `git add file1.txt`
          described_class.new(session_id: nil, stage: :all).run
          git_log = Git.open(Dir.pwd).log.execute
          expect(git_log.count).to eq(2)
          # Both files must be committed because :all stages everything
          expect_commit(
            git_log.first,
            <<~EO_COMMIT,
              1-line summary of diff from cached

              Change intent of the diff from cached

              Co-authored by X-Aeon AI Agents:
              * Test Agent
            EO_COMMIT
            <<~EO_PATCH
              diff --git a/file1.txt b/file1.txt
              index git_short_hash..git_short_hash git_file_mode
              --- a/file1.txt
              +++ b/file1.txt
              @@ -1 +1 @@
              -original1
              +modified1
              diff --git a/file2.txt b/file2.txt
              index git_short_hash..git_short_hash git_file_mode
              --- a/file2.txt
              +++ b/file2.txt
              @@ -1 +1 @@
              -original2
              +modified2
            EO_PATCH
          )
        end
      end
    end

    context 'when --stage if_empty is used (default)' do
      it 'does not stage additional files when the staging area is already populated' do
        with_git_workspace(files: { 'file1.txt' => "original1\n", 'file2.txt' => "original2\n" }) do
          File.write('file1.txt', "modified1\n")
          File.write('file2.txt', "modified2\n")
          `git add file1.txt`
          described_class.new(session_id: nil, stage: :if_empty).run
          git_log = Git.open(Dir.pwd).log.execute
          expect(git_log.count).to eq(2)
          expect_commit(
            git_log.first,
            <<~EO_COMMIT,
              1-line summary of diff from cached

              Change intent of the diff from cached

              Co-authored by X-Aeon AI Agents:
              * Test Agent
            EO_COMMIT
            <<~EO_PATCH
              diff --git a/file1.txt b/file1.txt
              index git_short_hash..git_short_hash git_file_mode
              --- a/file1.txt
              +++ b/file1.txt
              @@ -1 +1 @@
              -original1
              +modified1
            EO_PATCH
          )
          expect(File.read('file2.txt')).to eq("modified2\n")
          diff = Git.open(Dir.pwd).diff('HEAD')
          expect(diff.map(&:path)).to include('file2.txt')
        end
      end
    end

    context 'when --stage none is used' do
      it 'does not create a commit when there are only unstaged changes' do
        with_git_workspace(files: { 'test.txt' => "original\n" }) do
          File.write('test.txt', "modified\n")
          described_class.new(session_id: nil, stage: :none).run
          git_log = Git.open(Dir.pwd).log.execute
          expect(git_log.count).to eq(1) # Only the initial commit
        end
      end

      it 'commits only the already staged changes' do
        with_git_workspace(files: { 'file1.txt' => "original1\n", 'file2.txt' => "original2\n" }) do
          File.write('file1.txt', "modified1\n")
          File.write('file2.txt', "modified2\n")
          `git add file1.txt`
          described_class.new(session_id: nil, stage: :none).run
          git_log = Git.open(Dir.pwd).log.execute
          expect(git_log.count).to eq(2)
          expect_commit(
            git_log.first,
            <<~EO_COMMIT,
              1-line summary of diff from cached

              Change intent of the diff from cached

              Co-authored by X-Aeon AI Agents:
              * Test Agent
            EO_COMMIT
            <<~EO_PATCH
              diff --git a/file1.txt b/file1.txt
              index git_short_hash..git_short_hash git_file_mode
              --- a/file1.txt
              +++ b/file1.txt
              @@ -1 +1 @@
              -original1
              +modified1
            EO_PATCH
          )
          expect(File.read('file2.txt')).to eq("modified2\n")
          diff = Git.open(Dir.pwd).diff('HEAD')
          expect(diff.map(&:path)).to include('file2.txt')
        end
      end
    end
  end
end
