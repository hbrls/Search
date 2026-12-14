# frozen_string_literal: true

# 本地安装 Search。先在项目中完成 frontend/nextjs/out 的构建。
#
# 在项目根目录登记本地 tap 和来源（tap-new 仅首次需要）：
#   brew tap-new local/backstage
#   mkdir -p "$(brew --repository)/Library/Taps/local/homebrew-backstage/Sources"
#   ln -sfn "$(pwd -P)/scripts/brew-install-search.rb" "$(brew --repository)/Library/Taps/local/homebrew-backstage/Formula/brew-install-search.rb"
#   ln -sfn "$(pwd -P)" "$(brew --repository)/Library/Taps/local/homebrew-backstage/Sources/brew-install-search"
#
# Formula 软链接与目标文件同名，统一使用 brew-install-search；类名为 BrewInstallSearch。
#
# 安装：
#   brew install local/backstage/brew-install-search
#   if [ ! -d "$(brew --prefix)/var/brew-install-search/.venv" ]; then
#     "$(brew --prefix python@3.12)/bin/python3.12" -m venv "$(brew --prefix)/var/brew-install-search/.venv"
#   fi
#   "$(brew --prefix)/var/brew-install-search/.venv/bin/python" -m pip install --disable-pip-version-check -r "$(brew --prefix)/opt/brew-install-search/libexec/app/requirements.txt"
#   # 编辑 $(brew --prefix)/var/brew-install-search/.env 后启动
#   brew services start local/backstage/brew-install-search
#
# 替换代码并同步依赖：
#   brew services stop local/backstage/brew-install-search
#   brew reinstall local/backstage/brew-install-search
#   "$(brew --prefix)/var/brew-install-search/.venv/bin/python" -m pip install --disable-pip-version-check -r "$(brew --prefix)/opt/brew-install-search/libexec/app/requirements.txt"
#   brew services start local/backstage/brew-install-search
#
# 程序由 Homebrew 管理，稳定入口为 opt/brew-install-search/libexec/app。
# var/brew-install-search 是 GPTR_DATA_DIR，包含 .venv、.env 和全部运行数据。
# reinstall / uninstall 均保留该持久目录。
# .venv 和依赖由用户在终端执行上述命令安装，pip 沿用用户的配置文件和源设置。
# 首次安装创建 .venv，重装复用；每次均运行 pip install -r，同步依赖。
# 依赖安装失败时，重新执行同一条 pip 命令。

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
      Search 已安装。

      程序目录：#{opt_libexec}/app
      Python 环境：#{venv_dir}
      配置文件：#{data_dir}/.env
      数据目录：#{data_dir}

      首次安装后，在终端创建 Python 环境（已有 .venv 则复用）：
        if [ ! -d #{venv_dir.to_s.shellescape} ]; then
          #{(Formula["python@3.12"].opt_bin/"python3.12").to_s.shellescape} -m venv #{venv_dir.to_s.shellescape}
        fi

      首次安装及每次重装后，在终端安装依赖，沿用用户的 pip 配置与源：
        #{(venv_dir/"bin/python").to_s.shellescape} -m pip install --disable-pip-version-check -r #{(opt_libexec/"app/requirements.txt").to_s.shellescape}

      编辑 .env 配置实际 API 密钥后启动：
        brew services start local/backstage/brew-install-search

      前台启动：
        #{HOMEBREW_PREFIX}/bin/brew-install-search

      默认访问地址：http://127.0.0.1:24567

      替换代码并同步依赖：
        brew services stop local/backstage/brew-install-search
        brew reinstall local/backstage/brew-install-search
        #{(venv_dir/"bin/python").to_s.shellescape} -m pip install --disable-pip-version-check -r #{(opt_libexec/"app/requirements.txt").to_s.shellescape}
        brew services start local/backstage/brew-install-search

      依赖安装失败时，重新执行上述 pip 命令。

      重装或卸载均保留 #{data_dir} 中的 .venv、.env 和运行数据。
    EOS
  end
end
