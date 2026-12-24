# frozen_string_literal: true

# 首次安装（在项目根目录执行）：
#   brew tap-new local/backstage
#   mkdir -p "$(brew --repository)/Library/Taps/local/homebrew-backstage/Sources"
#   ln -sfn "$(pwd -P)/scripts/brew-install-search.rb" "$(brew --repository)/Library/Taps/local/homebrew-backstage/Formula/brew-install-search.rb"
#   ln -sfn "$(pwd -P)" "$(brew --repository)/Library/Taps/local/homebrew-backstage/Sources/brew-install-search"
#   brew install local/backstage/brew-install-search
#   if [ ! -d "$(brew --prefix)/var/brew-install-search/.venv" ]; then
#     "$(brew --prefix python@3.12)/bin/python3.12" -m venv "$(brew --prefix)/var/brew-install-search/.venv"
#   fi
#   "$(brew --prefix)/var/brew-install-search/.venv/bin/python" -m pip install --disable-pip-version-check -r "$(brew --prefix)/opt/brew-install-search/libexec/app/requirements.txt"
#   # 编辑 $(brew --prefix)/var/brew-install-search/.env 后启动
#   brew services start local/backstage/brew-install-search
#
# 升级重装（在项目根目录执行，替换代码并同步依赖）：
#   pnpm --filter frontend build
#   brew services stop local/backstage/brew-install-search
#   brew reinstall local/backstage/brew-install-search
#   "$(brew --prefix)/var/brew-install-search/.venv/bin/python" -m pip install --disable-pip-version-check -r "$(brew --prefix)/opt/brew-install-search/libexec/app/requirements.txt"
#   brew services start local/backstage/brew-install-search
#
# 默认访问地址：http://127.0.0.1:24567
#
# 程序目录：$(brew --prefix)/opt/brew-install-search/libexec/app
# Python 环境：$(brew --prefix)/var/brew-install-search/.venv
# 配置文件：$(brew --prefix)/var/brew-install-search/.env
# 数据目录：$(brew --prefix)/var/brew-install-search（GPTR_DATA_DIR）
#
# 重装或卸载均保留数据目录中的 .venv、.env 和运行数据。
# pip 沿用用户的配置和源；依赖安装失败时，重新执行对应的 pip 命令。

require "download_strategy"
require "fileutils"
require "shellwords"
require "tmpdir"
require "uri"

# 将本地部署文件暂存到 Homebrew 缓存，再显式按目录复制到构建目录。
# 每次 fetch 都重新复制，包含未提交的源码和已构建的 out。
class BrewInstallSearchLocalDownloadStrategy < AbstractDownloadStrategy
  SOURCE_FILES = %w[main.py requirements.txt].freeze
  SOURCE_DIRECTORIES = %w[backend gpt_researcher multi_agents frontend/nextjs/out].freeze
  EXCLUDED_NAMES = %w[
    __pycache__ __cache__ .venv .git .pytest_cache .mypy_cache .ruff_cache
    node_modules .DS_Store
  ].freeze

  def cached_location
    @cached_location ||= cache/"brew-install-search--local-source"
  end

  def fetch(timeout: nil)
    source = Pathname(URI::DEFAULT_PARSER.unescape(URI.parse(url).path))
    unless source.directory?
      raise "Search 项目目录不存在，请在项目根目录重新登记 Sources/brew-install-search 软链接：#{source}"
    end

    source = source.realpath
    SOURCE_FILES.each do |relative_path|
      raise "缺少部署文件：#{source/relative_path}" unless (source/relative_path).file?
    end
    SOURCE_DIRECTORIES.each do |relative_path|
      raise "缺少部署目录：#{source/relative_path}" unless (source/relative_path).directory?
    end
    unless (source/"frontend/nextjs/out/index.html").file?
      raise "缺少 frontend/nextjs/out/index.html，请先完成前端生产构建"
    end

    ohai "复制 Search 本地部署文件", source
    cache.mkpath
    staging = Pathname(Dir.mktmpdir("brew-install-search-source-", cache))
    begin
      (SOURCE_FILES + SOURCE_DIRECTORIES).each do |relative_path|
        copy_deployment_entry(source/relative_path, staging/relative_path)
      end
      FileUtils.rm_rf(cached_location)
      FileUtils.mv(staging, cached_location)
    ensure
      FileUtils.rm_rf(staging) if staging.exist?
    end
  end

  def stage(&block)
    # cached_location 是目录，不能使用基类面向压缩包的自动识别流程。
    UnpackStrategy::Directory.new(cached_location).extract(
      to: Pathname.pwd, verbose: verbose? && !quiet?
    )
    chdir(&block) if block
  end

  private

  def copy_deployment_entry(source, destination, ancestors = [])
    basename = source.basename.to_s
    return if EXCLUDED_NAMES.include?(basename)
    return if basename == ".env" || basename.start_with?(".env.")
    return if basename.end_with?(".pyc", ".pyo")

    if source.directory?
      resolved = source.realpath
      raise "部署目录包含循环软链接：#{source}" if ancestors.include?(resolved)

      destination.mkpath
      source.children.each do |child|
        copy_deployment_entry(child, destination/child.basename, ancestors + [resolved])
      end
    elsif source.file?
      destination.dirname.mkpath
      # 复制文件内容，避免部署文件仍通过软链接依赖项目工作目录。
      FileUtils.copy_file(source, destination, true)
    else
      raise "无法复制部署文件：#{source}"
    end
  end
end

class BrewInstallSearch < Formula
  desc "Local Search backend with a built-in static frontend"
  homepage "https://github.com/hbrls/Search"
  # Homebrew 要求提供版本；本地代码更新统一使用 brew reinstall。
  version "0"
  source_path = HOMEBREW_REPOSITORY/"Library/Taps/local/homebrew-backstage/Sources/brew-install-search"
  source_url_path = URI::DEFAULT_PARSER.escape(source_path.to_s, %r{[^A-Za-z0-9/._~-]})
  url "file://#{source_url_path}", using: BrewInstallSearchLocalDownloadStrategy
  license "MIT"

  depends_on "python@3.12"

  def data_dir
    var/"brew-install-search"
  end

  def venv_dir
    data_dir/".venv"
  end

  def app_dir
    libexec/"app"
  end

  def install
    app_dir.mkpath
    app_dir.install "main.py", "requirements.txt", "backend", "gpt_researcher", "multi_agents"
    (app_dir/"frontend/nextjs").mkpath
    (app_dir/"frontend/nextjs").install "frontend/nextjs/out"

    (bin/"brew-install-search").write <<~SH
      #!/bin/sh
      export GPTR_DATA_DIR=#{data_dir.to_s.shellescape}
      exec #{(venv_dir/"bin/python").to_s.shellescape} #{(opt_libexec/"app/main.py").to_s.shellescape} "$@"
    SH
    (bin/"brew-install-search").chmod 0755

    data_dir.mkpath
    (data_dir/"logs").mkpath

    env_file = data_dir/".env"
    unless env_file.exist?
      # 直接生成正式配置。实际密钥由用户写入，已有配置不覆盖。
      env_file.open("wx", 0600) do |file|
        file.write <<~ENV
          HOST=127.0.0.1
          PORT=24567
          LOG_LEVEL=INFO

          # 在此填写实际的模型与搜索服务配置。
          # OPENAI_API_KEY=
          # TAVILY_API_KEY=
        ENV
      end
    end
  end

  service do
    run [opt_bin/"brew-install-search"]
    keep_alive true
    working_dir var/"brew-install-search"
    log_path var/"brew-install-search/logs/stdout.log"
    error_log_path var/"brew-install-search/logs/stderr.log"
  end

  def caveats
    <<~EOS
      Search 安装成功。
    EOS
  end
end
