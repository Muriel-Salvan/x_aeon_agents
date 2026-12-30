describe XAeonAgents::Agents::DeveloperAgent do
  describe 'getting the requirements from the user' do
    before do
      stub_agent_run(
        stub_handler: lambda { |agent, **kwargs|
          case agent
          when XAeonAgents::Agents::PlanGeneratorAgent
            { plan: "Detailed step-by-step plan for requirements \"#{kwargs[:requirements]}\"" }
          else
            {}
          end
        }
      )
    end

    it 'asks the user to write the requirements in a file when none are given' do
      requirements_file_path = nil
      stub_review_content do |file_path|
        next unless File.basename(file_path).end_with?('-requirements.md')

        requirements_file_path = file_path
        File.write(file_path, "Add a new feature\n")
      end
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        described_class.new(session_id: nil, commit: false).run(requirements: nil)

        # The file is created empty inside the requirements directory of the data directory
        expect(requirements_file_path).not_to be_nil
        expect(File.expand_path(File.dirname(requirements_file_path))).to eq(
          File.join(XAeonAgents::Config.data_dir, 'requirements')
        )
        expect(opened_review_files.first[:content]).to eq ''
        # The content written by the user is read back and used as the requirements
        expect(find_run_calls_for(XAeonAgents::Agents::PlanGeneratorAgent)[:kwargs][:requirements]).to eq 'Add a new feature'
        expect(find_run_calls_for(XAeonAgents::Agents::DocumenterAgent)[:kwargs][:requirements]).to eq 'Add a new feature'
        # The temporary file has been cleaned up (debug mode is disabled in tests)
        expect(File.exist?(requirements_file_path)).to be false
      end
    end

    it 'asks the user to write the requirements in a file when the given requirements are blank' do
      stub_review_content do |file_path|
        File.write(file_path, "Add a new feature\n") if File.basename(file_path).end_with?('-requirements.md')
      end
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        described_class.new(session_id: nil, commit: false).run(requirements: '   ')

        expect(find_run_calls_for(XAeonAgents::Agents::PlanGeneratorAgent)[:kwargs][:requirements]).to eq 'Add a new feature'
      end
    end

    it 'fails when the user does not write any requirements' do
      stub_review_content
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        expect do
          described_class.new(session_id: nil, commit: false).run(requirements: nil)
        end.to raise_error(RuntimeError, /No requirements to implement/)
        expect(find_run_calls_for(XAeonAgents::Agents::PlanGeneratorAgent)).to be_nil
      end
    end

    it 'fails without opening any file when the interactive mode is disabled and no requirements are given' do
      XAeonAgents::Config.interactive = false
      stub_review_content
      with_git_workspace(files: { 'test.txt' => "original\n" }) do
        expect do
          described_class.new(session_id: nil, commit: false).run(requirements: nil)
        end.to raise_error(RuntimeError, /No requirements to implement/)
        expect(opened_review_files).to be_empty
      end
    end
  end
end
