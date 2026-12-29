module XAeonAgentsTest
  module Helpers
    # Helpers for stubbing the review_content flow
    module ReviewContent
      # Commands used by XAeonAgents::Helpers.open_file to open a file, depending on the host OS
      OPEN_FILE_COMMANDS = %w[explorer.exe open xdg-open].freeze
      # Fake process ID returned when a file opening is intercepted
      OPENED_FILE_PID = 123_456

      # Files that were opened for review during the test
      #
      # @return [Array<Hash{Symbol => Object}>] List of files opened for review. Each description has the following properties:
      #   - path [String] The file path
      #   - content [String] The file content
      def opened_review_files
        @opened_review_files || []
      end

      # Content of the last file opened for review during the test
      #
      # @return [String, nil] Content of the last opened review file, or nil if none
      def reviewed_content
        opened_review_files.last&.[](:content)
      end

      # Stub the process launched by Helpers.open_file and $stdin.gets to avoid interactive prompts during tests.
      # Only the process launches opening a file are intercepted: other Process.spawn / Process.detach calls
      # (for example the ones done by Open3.popen3 in Helpers.run_cmd) are left untouched.
      #
      # @param stdin_response [String, Array<String>] Value (or list of values) to return from $stdin.gets.
      # @yield [file_path] Optional block called when Helpers.open_file launches the file opening process.
      #   The file has already been written with the content to review.
      #   Use this to modify the file (simulating user editing) before $stdin.gets returns.
      # @yieldparam file_path [String] The path of the file being opened for review
      def stub_review_content(stdin_response: '', &on_file_open)
        @opened_review_files = []
        allow(Process).to receive(:spawn).and_call_original
        OPEN_FILE_COMMANDS.each do |open_command|
          allow(Process).to receive(:spawn).with(open_command, kind_of(String)) do |_cmd, file_path|
            @opened_review_files << { path: file_path, content: File.read(file_path) }
            on_file_open&.call(file_path)
            OPENED_FILE_PID
          end
        end
        allow(Process).to receive(:detach).and_call_original
        allow(Process).to receive(:detach).with(OPENED_FILE_PID).and_return(Thread.current)
        allow($stdin).to receive(:gets).and_return(*(stdin_response.is_a?(Array) ? stdin_response : [stdin_response]))
      end
    end
  end
end
