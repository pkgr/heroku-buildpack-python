# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'tmpdir'

RSpec.describe 'local Python runtime downloads' do
  let(:downloader) { File.expand_path('../bin/download-python-runtime', __dir__) }

  it 'requests and extracts the requested runtime through BUILDCURL_URL' do
    Dir.mktmpdir do |directory|
      fake_bin = File.join(directory, 'bin')
      source = File.join(directory, 'source')
      destination = File.join(directory, 'destination')
      archive = File.join(directory, 'runtime.tgz')
      arguments = File.join(directory, 'curl-arguments')
      FileUtils.mkdir_p([fake_bin, source, destination])
      File.write(File.join(source, 'python'), 'runtime payload')
      system('tar', 'czf', archive, '-C', source, '.', exception: true)

      File.write(File.join(fake_bin, 'curl'), <<~SH)
        #!/usr/bin/env bash
        printf '%s\n' "$@" > "$CURL_ARGUMENTS"
        /bin/cat "$CURL_ARCHIVE"
      SH
      File.write(File.join(fake_bin, 'cat'), <<~SH)
        #!/usr/bin/env bash
        if [[ "$1" == "/etc/version" ]]; then
          echo ubuntu:24.04
        else
          exec /bin/cat "$@"
        fi
      SH
      FileUtils.chmod(0o755, [File.join(fake_bin, 'curl'), File.join(fake_bin, 'cat')])

      environment = {
        'BUILDCURL_URL' => 'http://127.0.0.1:1234/',
        'CURL_ARGUMENTS' => arguments,
        'CURL_ARCHIVE' => archive,
        'PATH' => "#{fake_bin}:#{ENV.fetch('PATH')}"
      }
      _stdout, stderr, status = Open3.capture3(
        environment,
        downloader,
        'python-3.10.8',
        destination,
        '/app/.heroku/python'
      )

      expect(status).to be_success, stderr
      expect(File.read(File.join(destination, 'python'))).to eq('runtime payload')
      expect(File.readlines(arguments, chomp: true)).to include(
        'http://127.0.0.1:1234/',
        'recipe=python',
        'version=3.10.8',
        'target=ubuntu:24.04',
        'prefix=/app/.heroku/python'
      )
    end
  end

  it 'uses the hosted compiler when BUILDCURL_URL is not set' do
    Dir.mktmpdir do |directory|
      fake_bin = File.join(directory, 'bin')
      source = File.join(directory, 'source')
      destination = File.join(directory, 'destination')
      archive = File.join(directory, 'runtime.tgz')
      arguments = File.join(directory, 'curl-arguments')
      FileUtils.mkdir_p([fake_bin, source, destination])
      File.write(File.join(source, 'python'), 'hosted runtime')
      system('tar', 'czf', archive, '-C', source, '.', exception: true)

      File.write(File.join(fake_bin, 'curl'), <<~SH)
        #!/usr/bin/env bash
        printf '%s\n' "$@" > "$CURL_ARGUMENTS"
        /bin/cat "$CURL_ARCHIVE"
      SH
      File.write(File.join(fake_bin, 'cat'), <<~SH)
        #!/usr/bin/env bash
        if [[ "$1" == "/etc/version" ]]; then
          echo ubuntu:24.04
        else
          exec /bin/cat "$@"
        fi
      SH
      FileUtils.chmod(0o755, [File.join(fake_bin, 'curl'), File.join(fake_bin, 'cat')])

      _stdout, stderr, status = Open3.capture3(
        {
          'BUILDCURL_URL' => nil,
          'CURL_ARGUMENTS' => arguments,
          'CURL_ARCHIVE' => archive,
          'PATH' => "#{fake_bin}:#{ENV.fetch('PATH')}"
        },
        downloader,
        'python-3.10.8',
        destination,
        '/app/.heroku/python'
      )

      expect(status).to be_success, stderr
      expect(File.read(File.join(destination, 'python'))).to eq('hosted runtime')
      expect(File.readlines(arguments, chomp: true)).to include('https://buildcurl.com')
    end
  end

  it 'propagates download failures without retrying' do
    Dir.mktmpdir do |directory|
      fake_bin = File.join(directory, 'bin')
      FileUtils.mkdir_p(fake_bin)
      File.write(File.join(fake_bin, 'curl'), <<~SH)
        #!/usr/bin/env bash
        echo called >> "$CURL_CALLS"
        exit 22
      SH
      FileUtils.chmod(0o755, File.join(fake_bin, 'curl'))
      calls = File.join(directory, 'calls')

      _stdout, _stderr, status = Open3.capture3(
        {
          'BUILDCURL_URL' => 'http://127.0.0.1:1234/',
          'CURL_CALLS' => calls,
          'PATH' => "#{fake_bin}:#{ENV.fetch('PATH')}"
        },
        downloader,
        'python-3.10.8',
        directory,
        '/app/.heroku/python'
      )

      expect(status).not_to be_success
      expect(File.readlines(calls).length).to eq(1)
    end
  end
end
