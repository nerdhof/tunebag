#
# TunebagDeviceCore — links CPython for device_shell_host bridge (dev) or
# optionally libtunebag_core (Rust) via TUNEBAG_CORE_LIB.
#
Pod::Spec.new do |s|
  s.name             = 'tunebag_device_core'
  s.version          = '0.1.0'
  s.summary          = 'Tunebag Device core MethodChannel (Python embed or libtunebag_core)'
  s.homepage         = 'https://github.com/tunebag/tunebag'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'Tunebag' => 'dev@tunebag.local' }
  s.source           = { :path => '.' }
  s.osx.deployment_target = '11.0'
  s.swift_version    = '5.0'

  core_lib = ENV['TUNEBAG_CORE_LIB'].to_s.strip

  s.source_files = 'Classes/**/*.{h,c,m,mm,swift}'
  # Weak stubs only exist so a dev build without the Rust dylib still links. When the dylib is
  # linked they must be gone: link order decides whether a weak archive member shadows the
  # dylib's strong symbols (it does when the archive precedes the dylib), which would silently
  # run the stubs (``tunebag_core_ensure_initialized() == false``).
  s.exclude_files = 'Classes/RustHostStubs.c' unless core_lib.empty?
  s.public_header_files = 'Classes/PythonEmbed.h', 'Classes/TunebagCoreEmbed.h'
  s.dependency 'FlutterMacOS'

  python = nil
  prefix = ENV['TUNEBAG_PYTHON_PREFIX'].to_s.strip
  unless prefix.empty?
    include = Dir.glob(File.join(prefix, 'include', 'python3.*')).max
    raise "TUNEBAG_PYTHON_PREFIX=#{prefix} has no include/python3.*" if include.nil?
    ver = File.basename(include).sub(/^python/, '')
    python = {
      mode: :prefix,
      include: include,
      libdir: File.join(prefix, 'lib'),
      ldflags: "-L\"#{File.join(prefix, 'lib')}\" -lpython#{ver}",
    }
  end

  # Homebrew kegs can ship a partial Python.framework (Versions/<ver> only,
  # no top-level Headers / Current symlinks). Accept only linkable frameworks.
  resolve_framework = lambda do |framework|
    framework = File.expand_path(framework.to_s.strip)
    return nil if framework.empty? || !File.directory?(framework)

    headers = File.join(framework, 'Headers')
    python_bin = File.join(framework, 'Python')
    if File.directory?(headers) && File.exist?(python_bin)
      return {
        mode: :framework,
        include: headers,
        framework_dir: File.dirname(framework),
        ldflags: '-framework Python',
      }
    end

    version_dir = File.join(framework, 'Versions', 'Current')
    unless File.directory?(version_dir)
      version_dir = Dir.glob(File.join(framework, 'Versions', '[0-9]*')).max
    end
    return nil if version_dir.nil? || version_dir.empty?

    headers = File.join(version_dir, 'Headers')
    python_bin = File.join(version_dir, 'Python')
    return nil unless File.directory?(headers) && File.exist?(python_bin)

    {
      mode: :dylib,
      include: headers,
      libdir: File.dirname(python_bin),
      ldflags: "\"#{python_bin}\"",
    }
  end

  if python.nil?
    explicit_fw = ENV['TUNEBAG_PYTHON_FRAMEWORK'].to_s.strip
    unless explicit_fw.empty?
      python = resolve_framework.call(explicit_fw)
      raise "Python.framework missing Headers/Python at #{File.expand_path(explicit_fw)}" if python.nil?
    end
  end

  if python.nil?
    %w[python@3.12 python@3.13 python@3.14 python@3.15 python3 python].each do |formula|
      brew_prefix = `brew --prefix #{formula} 2>/dev/null`.strip
      next if brew_prefix.empty?
      candidate = File.join(brew_prefix, 'Frameworks', 'Python.framework')
      python = resolve_framework.call(candidate)
      break unless python.nil?
    end
    if python.nil?
      homebrew_fw = '/opt/homebrew/Frameworks/Python.framework'
      python = resolve_framework.call(homebrew_fw)
    end
  end

  if python.nil?
    py = ENV['TUNEBAG_PYTHON'].to_s.strip
    py = `command -v python3 2>/dev/null`.strip if py.empty?
    cfg = ''
    cfg = `#{py}-config --includes 2>/dev/null`.strip unless py.empty?
    cfg = `python3-config --includes 2>/dev/null`.strip if cfg.empty?
    raise <<~MSG if cfg.empty?
      Could not locate CPython for TunebagDeviceCore.
      Set one of:
        export TUNEBAG_PYTHON_PREFIX="$(python3 -c 'import sys; print(sys.prefix)')"
        export TUNEBAG_PYTHON_FRAMEWORK="$(brew --prefix python@3.12)/Frameworks/Python.framework"
      Then re-run: cd apps/shell/macos && pod install
    MSG
    include = cfg.split.find { |p| p.start_with?('-I') }&.sub(/^-I/, '')
    raise "python3-config returned no -I include: #{cfg}" if include.nil? || include.empty?
    resolved_prefix = File.expand_path('../..', include)
    libdir = File.join(resolved_prefix, 'lib')
    ver = File.basename(include).sub(/^python/, '')
    python = {
      mode: :prefix,
      include: include,
      libdir: libdir,
      ldflags: "-L\"#{libdir}\" -lpython#{ver}",
    }
  end

  other_ldflags = "$(inherited) #{python[:ldflags]}"
  unless core_lib.empty?
    other_ldflags = "#{other_ldflags} \"#{File.expand_path(core_lib)}\""
  end

  header_paths = "$(inherited) \"#{python[:include]}\""
  framework_paths = '$(inherited)'
  library_paths = '$(inherited)'
  if python[:mode] == :framework
    framework_paths = "$(inherited) \"#{python[:framework_dir]}\""
  elsif python[:mode] == :dylib || python[:mode] == :prefix
    library_paths = "$(inherited) \"#{python[:libdir]}\"" if python[:libdir]
  end

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'HEADER_SEARCH_PATHS' => header_paths,
    'FRAMEWORK_SEARCH_PATHS' => framework_paths,
    'LIBRARY_SEARCH_PATHS' => library_paths,
    'OTHER_LDFLAGS' => other_ldflags,
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'OTHER_CFLAGS' => '$(inherited) -Wno-deprecated-declarations',
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -Wno-deprecated-declarations',
  }
  s.user_target_xcconfig = {
    'HEADER_SEARCH_PATHS' => header_paths,
    'FRAMEWORK_SEARCH_PATHS' => framework_paths,
    'LIBRARY_SEARCH_PATHS' => library_paths,
    'OTHER_LDFLAGS' => other_ldflags,
  }
end
