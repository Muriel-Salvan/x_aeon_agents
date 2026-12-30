require 'diffy'

module XAeonAgents
  module Agents
    # Agent responsible for developing some requirements
    class DeveloperAgent < ComposableAgents::Agent
      prepend AgentDefaults

      # Define input artifacts contracts
      #
      # @return [Hash{Symbol => Object}] Set of input artifacts description, per artifact name
      def input_artifacts_contracts
        {
          requirements: {
            description: 'The initial requirements that need to be implemented',
            optional: true
          }
        }
      end

      # Constructor
      #
      # @param commit [Boolean] Should we commit files at every step?
      # @param pr_base_ref [String, nil] The git ref (branch name) of the base of the Github Pull Request to
      #   create with this implementation, or nil to not create any Pull Request
      # @param agent_params [Hash{Symbol => Object}] Extra agent parameters
      def initialize(commit: false, pr_base_ref: nil, **agent_params)
        super(name: 'Developer', **agent_params)
        @commit = commit
        @pr_base_ref = pr_base_ref
      end

      # Execute the agent to generate some output artifacts based on some input artifacts.
      #
      # @param requirements [String, nil] Requirements to be implemented, or nil to ask the user to write them
      #   in a file (requires the interactive mode to be enabled)
      # @return [Hash{Symbol => Object}] Output artifacts content
      def run(requirements: nil)
        super
        # Initial artifacts
        task(:setup_requirements, name: 'Setup requirements', intent: 'Initialize requirements from the current commit') do
          @artifacts.merge!(
            requirements: resolve_requirements(requirements),
            base_sha: Helpers.git.gcommit('HEAD').sha,
            pr_base_ref: @pr_base_ref
          )
        end

        planner_agent = new_agent(PlannerAgent)
        task(planner_agent, intent: 'Devise an implementation plan for the requirements')

        coder_agent = new_agent(CoderAgent)

        task(
          coder_agent,
          intent: 'Implement the requirements following the implementation plan',
          user_instructions: "Read the implementation plan file `#{coder_agent.artifact_ref(:plan)}` and follow all its steps."
        )
        logger.info "Coder changes: #{Helpers.git.status_info.changed.keys.join(', ')}"

        task(new_agent(CommitterAgent, user_review: false, stage: :all, authors: [coder_agent]), intent: 'Commit coder changes') if @commit

        tester_agent = nil
        tests_cmd = Config.test_project_cmd
        unless tests_cmd.nil?
          task(:test, name: 'Verify tests', intent: 'Make sure tests are succeeding') do
            @artifacts[:tests_cmd] = tests_cmd
            idx_test = 0
            loop do
              task(:run_tests, name: "Run tests (pass ##{idx_test})", intent: 'Check for regressions') do
                test_result = Helpers.run_cmd(tests_cmd, expected_exit_status: nil)
                logger.info "Tests ##{idx_test} exit status: #{test_result[:exit_status]}"
                @artifacts[:tests_output] = <<~EO_ARTIFACT
                  ```
                  #{test_result[:stdout]}
                  ```
                EO_ARTIFACT
                @artifacts[:tests_exit_status] = test_result[:exit_status]
              end
              break if @artifacts[:tests_exit_status]&.zero?

              @artifacts[:files_diffs] = Helpers.artifact_files_diffs(@artifacts[:base_sha])
              tester_agent = new_agent(TesterAgent)
              task(
                tester_agent,
                intent: 'Fix failing tests',
                user_instructions: {
                  ordered_list: [
                    <<~EO_STEP,
                      Understand the initial requirements from the file `#{tester_agent.artifact_ref(:requirements)}`

                      - Understand those requirements and their intent.
                    EO_STEP
                    <<~EO_STEP,
                      Understand the implementation plan from the file `#{tester_agent.artifact_ref(:plan)}`

                      - Understand all the steps of the implementation plan.
                    EO_STEP
                    <<~EO_STEP,
                      Understand the file changes from the file `#{tester_agent.artifact_ref(:files_diffs)}`

                      - Understand what was the intent of the developer implementing the requirements.
                    EO_STEP
                    <<~EO_STEP,
                      Read and analyze the full output of unit tests from the file `#{tester_agent.artifact_ref(:tests_output)}`

                      - Check every error reported in the output.
                    EO_STEP
                    'Fix any issue that unit tests are surfacing, while keeping the original intent of the requirements',
                    'Remember any inconsistency and modification you need to make to the implementation plan ' \
                      'so that your fixes are in-line with a better implementation plan',
                    <<~EO_STEP,
                      Make sure all tests are running without issue after your fixes

                      - You can run tests again using the tests command given in the file `#{tester_agent.artifact_ref(:tests_cmd)}` to test your own fixes.
                    EO_STEP
                    <<~EO_STEP
                      Write your modifications of the implementation plan, if any, to the file `#{tester_agent.artifact_ref(:plan_modifications)}`

                      - Only write this file if your fixes required diverging from the implementation plan.
                      - Do not write this file if the implementation plan did not change.
                    EO_STEP
                  ]
                }
              )
              logger.info "Tester changes: #{Helpers.git.status_info.changed.keys.join(', ')}"
              # Integrate potential implementation plan modifications
              if @artifacts[:plan_modifications] && !@artifacts[:plan_modifications].strip.empty?
                plan_modifications = @artifacts.delete(:plan_modifications)
                @artifacts[:plan] = <<~EO_PLAN
                  #{@artifacts[:plan].strip}

                  # Revision ##{idx_test} to the implementation plan

                  #{ComposableAgents::Utils::Markdown.align_markdown_headers(plan_modifications, level: 2)}

                EO_PLAN
              end
              task(new_agent(CommitterAgent, user_review: false, stage: :all, authors: [tester_agent]), intent: 'Commit tester changes') if @commit
              idx_test += 1
            end
          end

          task(new_agent(CommitterAgent, user_review: false, stage: :all, authors: [tester_agent].compact), intent: 'Commit final tester changes') if @commit
        end

        documenter_agent = new_agent(DocumenterAgent)
        @artifacts[:files_diffs] = Helpers.artifact_files_diffs(@artifacts[:base_sha])

        task(
          documenter_agent,
          intent: 'Document the changes',
          user_instructions: {
            ordered_list: [
              <<~EO_STEP,
                Read and analyze the initial requirements from the file `#{documenter_agent.artifact_ref(:requirements)}`

                - Those give you information about the requirements you should be documenting.
              EO_STEP
              <<~EO_STEP,
                Read and analyze all the steps of the implementation plan from the file `#{documenter_agent.artifact_ref(:plan)}`

                - Those give you every step that should have been followed for this new development.
              EO_STEP
              <<~EO_STEP,
                Read and analyze the concrete changes from the file `#{documenter_agent.artifact_ref(:files_diffs)}`

                - Understand what was the intent of the developer implementing those requirements.
              EO_STEP
              <<~EO_STEP,
                Decide if documentation is needed

                Before making any change, classify the development:

                - If the change affects:
                  - Features
                  - Usage
                  - APIs
                  - Behavior visible to users
                  → Documentation update MAY be required

                - If the change is:
                  - Internal refactor
                  - Cleanup (removal of useless content)
                  - Formatting
                  - Documentation-only removal of irrelevant info
                  → NO documentation update is required

                If no documentation is required:
                → STOP and do nothing
              EO_STEP
              <<~EO_STEP,
                Explore the filesystem to locate documentation files

                Guidelines:
                - Start with README.md and docs/**/*.md if they exist.
                - Look for files mentioning related features or APIs.
                - Find documentation files that are referenced recursively from other documentation files.
                - Understand the documentation structure and content.
                - If no relevant documentation is found, proceed by assuming documentation needs to be created or extended.
                - If you are unsure which documentation file to update: default to updating README.md.

                This step is best-effort and should not block progress.
              EO_STEP
              <<~EO_STEP
                Update the relevant documentation files

                - Only perform this step if you think documentation is required.
                - Use the artifact files as the source of truth for understanding the changes to be documented.
                - Use the filesystem to locate where documentation should be updated.
                - After exploring the filesystem, if relevant documentation files are found: update them.

                When updating documentation:
                - Modify existing sections if they already describe related functionality.
                - Add new sections if the feature is not documented.
                - Keep consistency with existing documentation style.
                - Prefer minimal, precise updates over large rewrites.
              EO_STEP
            ]
          }
        )
        logger.info "Documenter changes: #{Helpers.git.status_info.changed.keys.join(', ')}"

        if @commit || @pr_base_ref
          task(
            new_agent(
              CommitterAgent,
              user_review: false,
              stage: :all,
              authors: (@commit ? [] : [coder_agent, tester_agent].compact) + [documenter_agent]
            ),
            intent: 'Commit documenter changes'
          )
        end

        if @pr_base_ref
          task(
            new_agent(
              PullRequestCreatorAgent,
              authors: [
                planner_agent.plan_generator_agent,
                coder_agent,
                tester_agent,
                documenter_agent
              ].compact
            ),
            intent: 'Push changes and create/update Pull Request'
          )
        end

        logger << 'Requirements implemented successfully'

        @artifacts
      end

      private

      # Get the requirements to implement, asking the user to write them in a dedicated file when none are given.
      #
      # The requirements are written in an empty temporary file located in the requirements directory of the data
      # directory, opened with the default application of the platform. Once the user has saved it and hit Enter, the
      # content of this file is read back and used as the requirements (see Helpers.review_content).
      #
      # @param requirements [String, nil] Requirements given to the agent, or nil (or blank) if none
      # @return [String] The requirements to implement
      def resolve_requirements(requirements)
        return requirements unless requirements.nil? || requirements.strip.empty?

        task(:input_requirements, name: 'Input requirements', intent: 'Ask the user to write the requirements in a file') do
          @artifacts[:requirements] = Helpers.review_content(
            reviews_dir: "#{Config.data_dir}/requirements",
            name: 'requirements.md',
            description: 'Requirements to implement (write them in this file, save it and hit Enter)',
            editable: true,
            promptable: false,
            content: ''
          ).first
        end
        return @artifacts[:requirements] unless @artifacts[:requirements].strip.empty?

        raise 'No requirements to implement: give them as an argument, or write them in the file opened for that ' \
          'purpose (the interactive mode needs to be enabled for that)'
      end
    end
  end
end
