describe XAeonAgents::Agents::DeveloperAgent do
  describe 'testing aspects of the development' do
    before do
      # Isolate the configuration loading from any real user configuration file
      allow(Dir).to receive(:home).and_return(temp_dir('home'))
      # Stub the review file opening and $stdin.gets to avoid interactive prompts during plan review
      stub_review_content
      # Override the default stub to return plan_modifications from TesterAgent
      stub_agent_run(
        stub_handler: lambda { |agent, **kwargs|
          case agent
          when XAeonAgents::Agents::PlanGeneratorAgent
            { plan: "Detailed step-by-step plan for requirements \"#{kwargs[:requirements]}\"" }
          when XAeonAgents::Agents::TesterAgent
            # Simulate a file modification
            File.write('test.rb', "puts 'Fixed test'\n")
            { plan_modifications: 'Fix the failing tests' }
          else
            {}
          end
        }
      )
    end

    # Load the project's config file, like the CLI does before running the agent.
    # The config file should be part of the git workspace files, defining the tests command.
    def with_test_project_cmd
      XAeonAgents::Config.load
    end

    # Stub the tests command to fail a given number of times before succeeding.
    #
    # @param failures_count [Integer] Number of times the tests command fails before succeeding
    def stub_failing_tests_command(failures_count)
      call_count = 0
      stub_command(
        'bundle exec rspec --format documentation',
        stdout: lambda do |_cmd|
          call_count += 1
          call_count <= failures_count ? "Test failure ##{call_count}\n" : "All tests passed\n"
        end,
        exit_status: lambda do |_cmd|
          call_count <= failures_count ? 1 : 0
        end
      )
    end

    it 'calls TesterAgent repeatedly until tests pass, validating inputs per call' do
      with_git_workspace(
        files: {
          'test.txt' => "original\n",
          '.x_aeon_agents.rb' => "test_project_cmd 'bundle exec rspec --format documentation'\n"
        }
      ) do
        with_test_project_cmd
        stub_failing_tests_command(2)
        described_class.new(session_id: nil, commit: false).run(requirements: 'Add a new feature')

        # TesterAgent should have been called exactly 2 times
        tester_run_calls = find_run_calls_for(XAeonAgents::Agents::TesterAgent, all: true)
        expect(tester_run_calls.size).to eq 2

        # ----------------------------------------------------------------------
        # Validate 1st TesterAgent call (after 1st test failure)
        #   The plan is still the original — no revisions have been appended yet.
        # ----------------------------------------------------------------------
        call1 = tester_run_calls[0]
        agent1 = call1[:agent]
        # The expected kwargs that won't change between various tests runs
        common_artifacts = {
          requirements: 'Add a new feature',
          tests_cmd: 'bundle exec rspec --format documentation',
          files_diffs: <<~EO_ARTIFACT,
            ### New untracked files



            ### git diff

            ```

            ```
          EO_ARTIFACT
          user_instructions: {
            ordered_list: [
              <<~EO_STEP,
                Understand the initial requirements from the file `#{agent1.artifact_ref(:requirements)}`

                - Understand those requirements and their intent.
              EO_STEP
              <<~EO_STEP,
                Understand the implementation plan from the file `#{agent1.artifact_ref(:plan)}`

                - Understand all the steps of the implementation plan.
              EO_STEP
              <<~EO_STEP,
                Understand the file changes from the file `#{agent1.artifact_ref(:files_diffs)}`

                - Understand what was the intent of the developer implementing the requirements.
              EO_STEP
              <<~EO_STEP,
                Read and analyze the full output of unit tests from the file `#{agent1.artifact_ref(:tests_output)}`

                - Check every error reported in the output.
              EO_STEP
              'Fix any issue that unit tests are surfacing, while keeping the original intent of the requirements',
              'Remember any inconsistency and modification you need to make to the implementation plan ' \
                'so that your fixes are in-line with a better implementation plan',
              <<~EO_STEP,
                Make sure all tests are running without issue after your fixes

                - You can run tests again using the tests command given in the file `#{agent1.artifact_ref(:tests_cmd)}` to test your own fixes.
              EO_STEP
              <<~EO_STEP
                Write your modifications of the implementation plan, if any, to the file `#{agent1.artifact_ref(:plan_modifications)}`

                - Only write this file if your fixes required diverging from the implementation plan.
                - Do not write this file if the implementation plan did not change.
              EO_STEP
            ]
          }
        }
        expect(call1[:kwargs]).to eq(
          **common_artifacts,
          plan: 'Detailed step-by-step plan for requirements "Add a new feature"',
          tests_output: <<~EO_ARTIFACT
            ```
            Test failure #1

            ```
          EO_ARTIFACT
        )

        # ----------------------------------------------------------------------
        # Validate 2nd TesterAgent call (after 2nd test failure)
        #   The plan now includes Revision #0 from the first TesterAgent run.
        # ----------------------------------------------------------------------
        expect(tester_run_calls[1][:kwargs]).to eq(
          **common_artifacts,
          files_diffs: <<~EO_ARTIFACT,
            ### New untracked files

            #### test.rb
            ```
            puts 'Fixed test'

            ```


            ### git diff

            ```

            ```
          EO_ARTIFACT
          plan: <<~EO_PLAN,
            Detailed step-by-step plan for requirements "Add a new feature"

            # Revision #0 to the implementation plan

            Fix the failing tests

          EO_PLAN
          tests_output: <<~EO_ARTIFACT
            ```
            Test failure #2

            ```
          EO_ARTIFACT
        )

        # Verify the input artifacts received by the DocumenterAgent (with revised plan)
        documenter_run_call = find_run_calls_for(XAeonAgents::Agents::DocumenterAgent)
        expect(documenter_run_call).not_to be_nil
        expect(documenter_run_call[:kwargs][:plan]).to eq(<<~EO_PLAN)
          Detailed step-by-step plan for requirements "Add a new feature"

          # Revision #0 to the implementation plan

          Fix the failing tests

          # Revision #1 to the implementation plan

          Fix the failing tests

        EO_PLAN
      end
    end

    it 'does not call TesterAgent when tests pass on the first run' do
      with_git_workspace(
        files: {
          'test.txt' => "original\n",
          '.x_aeon_agents.rb' => "test_project_cmd 'bundle exec rspec --format documentation'\n"
        }
      ) do
        with_test_project_cmd
        stub_failing_tests_command(0)
        described_class.new(session_id: nil, commit: false).run(requirements: 'Add a new feature')

        # No test failed, so TesterAgent has never been called
        expect(find_run_calls_for(XAeonAgents::Agents::TesterAgent)).to be_nil
        # The DocumenterAgent receives the original, unmodified plan
        expect(find_run_calls_for(XAeonAgents::Agents::DocumenterAgent)[:kwargs][:plan]).to eq(
          'Detailed step-by-step plan for requirements "Add a new feature"'
        )
      end
    end

    context 'when TesterAgent reports no plan modification' do
      before do
        # Override the default stub to report no plan modification from TesterAgent
        stub_agent_run(
          stub_handler: lambda { |agent, **kwargs|
            case agent
            when XAeonAgents::Agents::PlanGeneratorAgent
              { plan: "Detailed step-by-step plan for requirements \"#{kwargs[:requirements]}\"" }
            when XAeonAgents::Agents::TesterAgent
              File.write('test.rb', "puts 'Fixed test'\n")
              {}
            else
              {}
            end
          }
        )
      end

      it 'does not modify the plan' do
        with_git_workspace(
          files: {
            'test.txt' => "original\n",
            '.x_aeon_agents.rb' => "test_project_cmd 'bundle exec rspec --format documentation'\n"
          }
        ) do
          with_test_project_cmd
          stub_failing_tests_command(1)
          described_class.new(session_id: nil, commit: false).run(requirements: 'Add a new feature')

          # TesterAgent has been called once, after the single test failure
          expect(find_run_calls_for(XAeonAgents::Agents::TesterAgent, all: true).size).to eq 1
          # TesterAgent received the plan unchanged
          expect(find_run_calls_for(XAeonAgents::Agents::TesterAgent)[:kwargs][:plan]).to eq(
            'Detailed step-by-step plan for requirements "Add a new feature"'
          )
          # No plan modification was reported, so the plan is not revised
          expect(find_run_calls_for(XAeonAgents::Agents::DocumenterAgent)[:kwargs][:plan]).to eq(
            'Detailed step-by-step plan for requirements "Add a new feature"'
          )
        end
      end
    end

    context 'when the config DSL does not define a tests command' do
      it 'skips the tests and commit steps, going directly to documentation' do
        with_git_workspace(files: { 'test.txt' => "original\n" }) do
          test_runs = []
          stub_command(
            /bundle exec rspec/,
            stdout: proc do |cmd|
              test_runs << cmd
              ''
            end
          )
          described_class.new(session_id: nil, commit: false).run(requirements: 'Add a new feature')

          # No tests have been run, and TesterAgent has never been called
          expect(test_runs).to be_empty
          expect(find_run_calls_for(XAeonAgents::Agents::TesterAgent)).to be_nil
          # Documentation is still generated, from the original plan
          expect(find_run_calls_for(XAeonAgents::Agents::DocumenterAgent)[:kwargs][:plan]).to eq(
            'Detailed step-by-step plan for requirements "Add a new feature"'
          )
        end
      end
    end

    context 'when plan modifications have different Markdown header levels' do
      before do
        # Override the TesterAgent stub to return modifications with different header levels per call
        tester_call_count = 0
        stub_agent_run(
          stub_handler: lambda { |agent, **kwargs|
            case agent
            when XAeonAgents::Agents::PlanGeneratorAgent
              { plan: "Detailed step-by-step plan for requirements \"#{kwargs[:requirements]}\"" }
            when XAeonAgents::Agents::TesterAgent
              tester_call_count += 1
              if tester_call_count == 1
                {
                  plan_modifications: <<~EO_MODIF.chomp
                    # Level 1 fix header

                    Content for first fix
                  EO_MODIF
                }
              else
                {
                  plan_modifications: <<~EO_MODIF.chomp
                    ### Level 3 fix header

                    Content for second fix
                  EO_MODIF
                }
              end
            else
              {}
            end
          }
        )
        stub_failing_tests_command(2)
      end

      it 'aligns Markdown headers correctly in the plan artifact' do
        with_git_workspace(
          files: {
            'test.txt' => "original\n",
            '.x_aeon_agents.rb' => "test_project_cmd 'bundle exec rspec --format documentation'\n"
          }
        ) do
          with_test_project_cmd
          described_class.new(session_id: nil, commit: false).run(requirements: 'Add a new feature')
          # The 2nd TesterAgent receives the plan with Revision #0, where headers were aligned to level 2
          expect(find_run_calls_for(XAeonAgents::Agents::TesterAgent, all: true)[1][:kwargs][:plan]).to eq <<~EO_PLAN
            Detailed step-by-step plan for requirements "Add a new feature"

            # Revision #0 to the implementation plan

            ## Level 1 fix header

            Content for first fix


          EO_PLAN
          # The DocumenterAgent receives the plan with both Revision #0 and Revision #1, each with headers aligned to level 2
          expect(find_run_calls_for(XAeonAgents::Agents::DocumenterAgent)[:kwargs][:plan]).to eq <<~EO_PLAN
            Detailed step-by-step plan for requirements "Add a new feature"

            # Revision #0 to the implementation plan

            ## Level 1 fix header

            Content for first fix

            # Revision #1 to the implementation plan

            ## Level 3 fix header

            Content for second fix


          EO_PLAN
        end
      end
    end

    context 'when several fix iterations are needed' do
      before do
        # Each TesterAgent run leaves a trace in its own conversation, so that we can verify
        # that an iteration does not inherit the messages of the previous one.
        tester_iteration = 0
        stub_agent_run(
          stub_handler: lambda { |agent, **_kwargs|
            case agent
            when XAeonAgents::Agents::PlanGeneratorAgent
              { plan: 'Detailed step-by-step plan for requirements "Add a new feature"' }
            when XAeonAgents::Agents::TesterAgent
              tester_iteration += 1
              agent.track_message(message: "Tester fix iteration ##{tester_iteration}", author: 'assistant')
              File.write('test.rb', "puts 'Fixed test'\n")
              { plan_modifications: "Fix the failing tests (iteration ##{tester_iteration})" }
            else
              {}
            end
          }
        )
      end

      it 'gives each fix iteration a new TesterAgent that does not know the previous iteration messages' do
        with_git_workspace(
          files: {
            'test.txt' => "original\n",
            '.x_aeon_agents.rb' => "test_project_cmd 'bundle exec rspec --format documentation'\n"
          }
        ) do
          with_test_project_cmd
          stub_failing_tests_command(2)
          described_class.new(session_id: nil, commit: false).run(requirements: 'Add a new feature')

          tester_agents = find_run_calls_for(XAeonAgents::Agents::TesterAgent, all: true).map { |run_call| run_call[:agent] }
          expect(tester_agents.size).to eq 2
          # A dedicated TesterAgent instance runs each fix iteration
          expect(tester_agents[0]).not_to be(tester_agents[1])
          # No iteration contains the messages of the previous one
          expect(tester_agents[0].conversation.map { |message| message[:message] }).to eq ['Tester fix iteration #1']
          expect(tester_agents[1].conversation.map { |message| message[:message] }).to eq ['Tester fix iteration #2']
        end
      end
    end
  end
end
