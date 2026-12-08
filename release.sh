#!/bin/bash

# Swallowdesk 发布工具（参考 SwallowP2p/release.sh 适配）
# 项目差异：版本权威来源 = pubspec.yaml（Flutter 项目，无 workspace Cargo.toml）；
#           下载资产前缀 = swallowdesk-；其余发布操作与 P2p 版一致

set -e

# 配置
get_remote_info() {
    local remote_info
    remote_info=$(git remote -v 2>/dev/null | head -1)
    if [ -z "$remote_info" ]; then
        return 1
    fi
    # 提取仓库路径，支持 origin 等名称
    echo "$remote_info" | sed -E 's/.*github\.com[:/]([^.]+).*/\1/' | awk '{print $1}'
}

# 支持环境变量覆盖（测试注入点）；默认从 git remote 自动提取
REPO_NAME="${RELEASE_REPO_NAME:-$(get_remote_info || echo "Swallowdesk")}"

# 版本号权威来源：pubspec.yaml version 字段（去掉 +build 号；CHANGELOG 版本策略与之一致）
get_pubspec_version() {
    grep -m1 '^version' "$(dirname "${BASH_SOURCE[0]}")/pubspec.yaml" 2>/dev/null | \
        sed -E 's/.*version:[[:space:]]*"?([^"+[:space:]]+).*/\1/' || echo "0.1.0"
}

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

echo_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

echo_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

echo_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

# 检查 Git 状态
check_git_status() {
    if ! git rev-parse --git-dir > /dev/null 2>&1; then
        echo_error "当前目录不是 Git 仓库"
        exit 1
    fi
}

# 获取最新版本号
get_latest_release() {
    curl -s "https://api.github.com/repos/$REPO_NAME/releases/latest" 2>/dev/null | \
        grep '"tag_name"' | sed -E 's/.*"([^"]+)".*/\1/' || echo ""
}

# 获取当前 git 版本
get_current_version() {
    # 获取本地最新正式 tag（过滤 -beta 测试版 tag——version:refname 排序会把
    # v0.1.3-beta.3 排在 v0.1.3 之前，导致正式发布推荐版本号被测试版干扰）
    git tag --sort=-version:refname 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -1 || echo "v0.0.0"
}

# 提交并推送代码
push_to_github() {
    echo ""
    echo "=== 提交代码到 GitHub ==="
    echo ""

    # 检查远程仓库
    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        exit 1
    fi
    echo_info "检测到远程仓库: $remote_name"

    # 检查分支
    current_branch=$(git branch --show-current)
    if [ "$current_branch" != "main" ]; then
        echo_warning "当前不在 main 分支 (当前: $current_branch)"
        read -p "是否切换到 main 分支? (y/n): " confirm
        if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
            if ! git show-ref --verify --quiet refs/heads/main; then
                echo_error "本地不存在 main 分支，无法切换"
                return 1
            fi
            if ! git checkout main; then
                echo_error "切换到 main 分支失败"
                return 1
            fi
            # 远程 main 由服务端合并更新，本地 main 通常落后 → 先同步，
            # 否则随后的 push 必然 non-ff 被拒
            echo_info "同步本地 main 到远程 main..."
            if ! git pull --ff-only "$remote_name" main; then
                echo_error "本地 main 与远程 main 已分叉，无法 fast-forward 同步，请手动处理"
                return 1
            fi
        else
            echo_info "继续在当前分支操作"
        fi
    fi
    current_branch=$(git branch --show-current)

    # 拉取远程最新引用（ahead/behind 判定与推送检测都依赖新鲜 tracking）
    echo_info "拉取远程最新代码..."
    if ! git fetch "$remote_name" --prune; then
        echo_error "git fetch 失败，请检查网络连接"
        return 1
    fi

    # 显示更改
    echo ""
    echo_info "当前更改:"
    git status --short

    # 用 porcelain 判定（覆盖 untracked/staged/modified；diff-index 会无视新建文件）
    echo ""
    if [ -z "$(git status --porcelain 2>/dev/null)" ]; then
        # 无新更改：若本地仍领先远程（如上次推送失败遗留的提交）则补推；
        # push 同时天然检测远程领先（non-ff 被拒 → 明确报错提示 pull）
        ahead=$(git rev-list --count "refs/remotes/$remote_name/$current_branch..$current_branch" 2>/dev/null || echo 0)
        if [ "$ahead" -gt 0 ]; then
            echo_info "工作区无新更改，但本地有 $ahead 个未推送提交，执行推送..."
        fi
        if ! git push "$remote_name" "$current_branch"; then
            echo_error "推送失败（远程包含本地没有的提交），请先执行 git pull 同步"
            return 1
        fi
        if [ "$ahead" -gt 0 ]; then
            echo_success "代码已成功推送到 GitHub!"
        else
            echo_info "没有需要提交的更改，本地与远程已同步"
        fi
        return 0
    fi

    echo ""
    read -p "输入提交信息 (留空使用默认): " commit_msg
    if [ -z "$commit_msg" ]; then
        commit_msg="Update: $(date '+%Y-%m-%d %H:%M:%S')"
    fi

    echo ""
    echo_info "执行: git add . && git commit -m '$commit_msg'"
    git add .
    if ! git commit -m "$commit_msg"; then
        echo_error "git commit 失败（可能是 pre-commit hook 拒绝或配置问题）"
        return 1
    fi

    echo ""
    echo_info "推送到 $remote_name/$current_branch..."
    if ! git push "$remote_name" "$current_branch"; then
        echo_error "推送失败（远程可能包含本地没有的提交），请先执行 git pull"
        return 1
    fi

    echo_success "代码已成功推送到 GitHub!"
}

# 发布版本
create_release() {
    echo ""
    echo "=== 创建新版本 ==="
    echo ""

    # 获取远程仓库名称
    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        exit 1
    fi
    echo_info "检测到远程仓库: $remote_name"

    # 正式版基准 = 远程 main 最新提交（纯远程操作：2026-12-08 用户要求不切本地分支、
    # 不改本地任何内容；beta 等分支发布测试版请用菜单 9）
    main_sha=$(git ls-remote "$remote_name" refs/heads/main 2>/dev/null | awk '{print $1}')
    if [ -z "$main_sha" ]; then
        echo_error "远程 $remote_name 不存在 main 分支，无法发布正式版"
        return 1
    fi
    echo_info "发布基准: $remote_name/main@$main_sha"

    # 获取当前版本（版本号从远程 main 的 pubspec.yaml 读取；gh 不可用时回退本地文件，仅作推荐展示）
    current_version=$(gh api "repos/$REPO_NAME/contents/pubspec.yaml?ref=main" \
        -H "Accept: application/vnd.github.raw" 2>/dev/null | \
        grep -m1 '^version' | \
        sed -E 's/.*version:[[:space:]]*"?([^"+[:space:]]+).*/\1/' || echo "")
    if [ -z "$current_version" ]; then
        current_version=$(get_pubspec_version)
        echo_warning "远程版本读取失败，回退本地 pubspec.yaml（推荐展示用）"
    fi
    echo_info "远程 main 当前版本: $current_version"

    # 生成推荐版本号：远程最新正式 tag 递增 patch（ls-remote 只读远程，与本地 tag 无关）；
    # glob 末尾 * 会连带匹配 -beta.N 预发布后缀，须显式过滤仅留纯正式 tag（sort -V
    # 会把 v1.0.3-beta.1 排在 v1.0.3 之后导致正式 tag 取值被预发布版顶掉）；
    # 无正式 tag 时回退远程 main 的 pubspec 版本（版本权威来源，v0.1.0 起）
    latest_tag=$(git ls-remote --tags "$remote_name" 'refs/tags/v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null | \
        grep -v '\^{}' | sed 's|.*refs/tags/||' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)
    echo_info "远程最新正式 tag: ${latest_tag:-（无）}"
    if [[ "$latest_tag" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
        major="${BASH_REMATCH[1]}"
        minor="${BASH_REMATCH[2]}"
        patch="${BASH_REMATCH[3]}"
        recommended_version="v${major}.${minor}.$((patch + 1))"
    elif [[ "$current_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
        recommended_version="v${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((BASH_REMATCH[3] + 1))"
    else
        recommended_version="v0.1.0"
    fi

    echo ""
    echo_info "推荐版本号: $recommended_version"
    echo ""
    read -p "输入新版本号 (留空使用推荐版本号 $recommended_version): " new_version

    # 如果用户直接回车，使用推荐版本号
    if [ -z "$new_version" ]; then
        new_version="$recommended_version"
    else
        # 验证版本格式并添加 v 前缀
        if [[ "$new_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            new_version="v$new_version"
        elif ! [[ "$new_version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo_error "版本号格式错误，请使用 *.*.* 格式"
            exit 1
        fi
    fi

    echo_info "创建版本: $new_version"

    # 检查远程是否已存在该版本（纯远程判断，不动本地 tag）
    if [ -n "$(git ls-remote --tags "$remote_name" "refs/tags/$new_version" 2>/dev/null)" ]; then
        echo_warning "远程已存在版本 $new_version"
        read -p "是否删除远程 tag 并重新发布? (y/n): " confirm
        if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
            git push "$remote_name" --delete "$new_version" 2>/dev/null && echo_info "已删除远程 tag: $new_version" || echo_warning "远程 tag 可能不存在或删除失败"
        else
            echo_info "已取消发布"
            return
        fi
    fi

    echo ""
    # 纯远程打 tag：本地对象库可能不含远程 main 最新提交（服务端 merge 场景），
    # 不能走本地 git tag + push refspec；直接 GitHub API 在服务端创建指向远程 main 的 lightweight tag
    echo_info "在远程 $remote_name/main@$main_sha 上创建 tag: $new_version（本地无任何改动）"
    if ! gh api -X POST "repos/$REPO_NAME/git/refs" \
        -f "ref=refs/tags/$new_version" -f "sha=$main_sha"; then
        echo_error "远程 tag 创建失败（gh 认证或权限问题?）"
        return 1
    fi

    echo_success "已创建版本 $new_version 并推送!"
    echo ""
    echo_info "tag 推送完成后，若仓库已配置 GitHub Actions 将自动开始构建各平台产物"
    echo_info "查看构建进度: https://github.com/$REPO_NAME/actions"
}

# 下载最新版本
download_latest() {
    echo ""
    echo "=== 下载最新版本 ==="
    echo ""

    # 获取最新版本信息
    echo_info "正在获取最新版本信息..."

    # 检查 GitHub CLI
    if command -v gh &> /dev/null && gh auth status &> /dev/null; then
        latest_info=$(gh release view --repo "$REPO_NAME" --json tagName,url 2>/dev/null || echo "")
        latest_version=$(echo "$latest_info" | grep -o '"tagName"[[:space:]]*:[[:space:]]*"[^"]*"' | cut -d'"' -f4)
    fi

    # 备用方案: 使用 API
    if [ -z "$latest_version" ]; then
        latest_version=$(get_latest_release)
    fi

    if [ -z "$latest_version" ]; then
        echo_error "无法获取最新版本，请检查仓库地址"
        exit 1
    fi

    echo_info "最新版本: $latest_version"

    # 获取可用的下载资产
    echo ""
    echo_info "可用下载包:"

    if command -v gh &> /dev/null && gh auth status &> /dev/null; then
        assets=$(gh release view "$latest_version" --repo "$REPO_NAME" --json assets -q '.assets[] | .name' 2>/dev/null || echo "")
        if [ -n "$assets" ]; then
            echo "$assets" | while read -r asset; do
                echo "  - $asset"
            done
        fi
    fi

    echo ""
    echo_info "下载链接: https://github.com/$REPO_NAME/releases/tag/$latest_version"

    # 选择下载类型（Swallowdesk 产物：各平台应用包）
    echo ""
    echo "选择下载类型:"
    echo "  1. macOS Apple Silicon (aarch64)"
    echo "  2. macOS Intel (x86_64)"
    echo "  3. Linux x86_64"
    echo "  4. Windows x86_64 (EXE)"
    read -p "请选择 (1-4): " download_type

    case $download_type in
        1)
            asset_pattern="*-aarch64-apple-darwin.zip"
            asset_file="swallowdesk-${latest_version}-aarch64-apple-darwin.zip"
            asset_ext="zip"
            ;;
        2)
            asset_pattern="*-x86_64-apple-darwin.zip"
            asset_file="swallowdesk-${latest_version}-x86_64-apple-darwin.zip"
            asset_ext="zip"
            ;;
        3)
            asset_pattern="*-x86_64-unknown-linux-gnu.zip"
            asset_file="swallowdesk-${latest_version}-x86_64-unknown-linux-gnu.zip"
            asset_ext="zip"
            ;;
        4)
            asset_pattern="*-x86_64-pc-windows-gnu.exe"
            asset_file="swallowdesk-${latest_version}-x86_64-pc-windows-gnu.exe"
            asset_ext="exe"
            ;;
        *)
            echo_error "无效选择"
            exit 1
            ;;
    esac

    echo ""
    read -p "确认下载? (y/n): " confirm
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo_info "已取消"
        return
    fi

    cd ~/Downloads
    echo_info "开始下载..."

    download_url=""
    if command -v gh &> /dev/null && gh auth status &> /dev/null; then
        download_url=$(gh release view "$latest_version" --repo "$REPO_NAME" --json assets -q ".assets[] | select(.name | test(\"$asset_pattern\")) | .url" 2>/dev/null || echo "")
    fi

    if [ -z "$download_url" ]; then
        # fallback 用确定资产名（asset_pattern 的 * 仅用于 gh 的 test() 过滤，进 URL 会 404）
        download_url="https://github.com/$REPO_NAME/releases/download/${latest_version}/${asset_file}"
    fi

    if command -v curl &> /dev/null; then
        curl -L -o "swallowdesk-${latest_version}.download" "$download_url" 2>&1
    elif command -v wget &> /dev/null; then
        wget -O "swallowdesk-${latest_version}.download" "$download_url"
    fi

    echo_success "下载完成!"
}

# 清除 GitHub Actions
clean_actions() {
    echo ""
    echo "=== 清除 GitHub Actions ==="
    echo ""
    echo "  1. 清除失败的 Actions"
    echo "  2. 清除所有 Actions"
    echo "  0. 返回"
    echo ""
    read -p "请选择: " sub_choice

    case $sub_choice in
        1)
            clean_failed_actions
            ;;
        2)
            clean_all_actions
            ;;
        0)
            return
            ;;
        *)
            echo_error "无效选择"
            ;;
    esac
}

# 清除失败的 GitHub Actions
clean_failed_actions() {
    echo ""
    echo "=== 清除失败的 GitHub Actions ==="
    echo ""

    if ! command -v gh &> /dev/null; then
        echo_error "需要安装 GitHub CLI"
        echo "安装命令: brew install gh"
        exit 1
    fi

    if ! gh auth status &> /dev/null; then
        echo_error "未登录 GitHub"
        echo "请运行: gh auth login"
        exit 1
    fi

    echo_info "获取失败的 Actions 运行..."

    failed_runs=$(gh run list --repo "$REPO_NAME" --status failure --json databaseId,workflowName --jq '.[] | "\(.databaseId) \(.workflowName)"' 2>/dev/null)

    if [ -z "$failed_runs" ]; then
        echo_info "没有失败的 Actions 运行"
        return
    fi

    echo ""
    echo_info "找到以下失败的运行:"
    echo "$failed_runs" | while read -r id name; do
        echo "  - [$id] $name"
    done

    echo ""
    read -p "确认删除所有失败运行? (y/n): " confirm
    if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
        echo ""
        echo_info "正在删除..."
        echo "$failed_runs" | while read -r id name; do
            gh run delete "$id" --repo "$REPO_NAME" 2>/dev/null && echo_success "已删除: $name ($id)" || echo_error "删除失败: $id"
        done
        echo_success "清理完成!"
    else
        echo_info "已取消"
    fi
}

# 清除所有 GitHub Actions
clean_all_actions() {
    echo ""
    echo "=== 清除所有 GitHub Actions ==="
    echo ""

    if ! command -v gh &> /dev/null; then
        echo_error "需要安装 GitHub CLI"
        echo "安装命令: brew install gh"
        exit 1
    fi

    if ! gh auth status &> /dev/null; then
        echo_error "未登录 GitHub"
        echo "请运行: gh auth login"
        exit 1
    fi

    echo_warning "此操作将删除所有 Actions 运行记录！"
    echo ""
    read -p "确认删除所有 Actions? (y/n): " confirm
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo_info "已取消"
        return
    fi

    echo ""
    echo_info "获取所有 Actions 运行..."

    all_runs=$(gh run list --repo "$REPO_NAME" --json databaseId --jq '.[] | .databaseId' 2>/dev/null)

    if [ -z "$all_runs" ]; then
        echo_info "没有 Actions 运行"
        return
    fi

    echo_info "正在删除..."
    deleted=0
    failed=0
    for id in $all_runs; do
        if gh run delete "$id" --repo "$REPO_NAME" 2>/dev/null; then
            ((deleted++)) || true
        else
            ((failed++)) || true
        fi
    done
    echo_success "已删除: $deleted 个, 失败: $failed 个"
}

# 删除 tag
delete_tag() {
    echo ""
    echo "=== 删除 Tag ==="
    echo ""
    echo "  1. 删除指定 Tag"
    echo "  2. 删除所有 Tags"
    echo "  0. 返回"
    echo ""
    read -p "请选择: " sub_choice

    case $sub_choice in
        1)
            delete_single_tag
            ;;
        2)
            delete_all_tags
            ;;
        0)
            return
            ;;
        *)
            echo_error "无效选择"
            ;;
    esac
}

# 删除指定 tag
delete_single_tag() {
    echo ""
    echo "=== 删除指定 Tag ==="
    echo ""

    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        exit 1
    fi

    echo_info "本地 Tags:"
    git tag --sort=-version:refname | head -10

    echo ""
    read -p "输入要删除的 tag 名称 (如 v0.1.0): " tag_name

    if [ -z "$tag_name" ]; then
        echo_error "请输入 tag 名称"
        exit 1
    fi

    if ! git tag | grep -q "^${tag_name}$"; then
        echo_error "本地未找到 tag: $tag_name"
        exit 1
    fi

    echo ""
    read -p "确认删除本地 tag '$tag_name'? (y/n): " confirm
    if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
        git tag -d "$tag_name"
        echo_success "已删除本地 tag: $tag_name"
    fi

    echo ""
    read -p "同时删除远程 tag '$tag_name'? (y/n): " confirm
    if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
        git push "$remote_name" --delete "$tag_name" 2>/dev/null && echo_success "已删除远程 tag: $tag_name" || echo_warning "远程 tag 可能不存在"
    fi
}

# 删除所有 tags
delete_all_tags() {
    echo ""
    echo "=== 删除所有 Tags ==="
    echo ""

    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        exit 1
    fi

    local_tags=$(git tag --sort=-version:refname 2>/dev/null)
    if [ -z "$local_tags" ]; then
        echo_info "没有本地 Tags"
        return
    fi

    echo_info "本地 Tags:"
    echo "$local_tags" | head -10
    echo ""

    echo_warning "此操作将删除所有本地和远程 Tags！"
    echo ""
    read -p "确认删除所有 Tags? (y/n): " confirm
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo_info "已取消"
        return
    fi

    echo ""
    echo_info "正在删除本地 Tags..."
    deleted_local=0
    for tag in $local_tags; do
        if git tag -d "$tag" 2>/dev/null; then
            ((deleted_local++)) || true
        fi
    done
    echo_success "已删除本地 Tags: $deleted_local 个"

    echo_info "正在删除远程 Tags..."
    deleted_remote=0
    failed_remote=0
    for tag in $local_tags; do
        if git push "$remote_name" --delete "$tag" 2>/dev/null; then
            ((deleted_remote++)) || true
        else
            ((failed_remote++)) || true
        fi
    done
    echo_success "已删除远程 Tags: $deleted_remote 个, 失败: $failed_remote 个"
}

# 重新触发最新版本的 GitHub Actions
rerun_latest_action() {
    echo ""
    echo "=== 重新触发最新版本的 GitHub Actions ==="
    echo ""

    # 检查 GitHub CLI
    if ! command -v gh &> /dev/null; then
        echo_error "需要安装 GitHub CLI"
        echo "安装命令: brew install gh"
        exit 1
    fi

    # 检查登录状态
    if ! gh auth status &> /dev/null; then
        echo_error "未登录 GitHub"
        echo "请运行: gh auth login"
        exit 1
    fi

    # 获取远程仓库名称
    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        exit 1
    fi
    echo_info "检测到远程仓库: $remote_name"

    # 获取最新 tag
    echo_info "获取最新版本 tag..."
    latest_tag=$(git tag --sort=-version:refname 2>/dev/null | head -1)

    if [ -z "$latest_tag" ]; then
        echo_error "未找到任何 tag"
        exit 1
    fi

    # 重触发基准 = 远程 main 最新提交（正式版语义；tag 落后旧提交时 CI
    # 跑的是旧提交上的 workflow——2026-12-07 用户需求：操作 6 必须重触发最新代码）
    echo_info "拉取远程 main 最新状态..."
    if ! git fetch "$remote_name" main --prune; then
        echo_error "git fetch 失败，请检查网络连接"
        return 1
    fi
    if ! git show-ref --verify --quiet "refs/remotes/$remote_name/main"; then
        echo_error "远程仓库无 main 分支"
        return 1
    fi
    latest_commit=$(git rev-parse --short "$remote_name/main")
    old_commit=$(git rev-parse --short "$latest_tag" 2>/dev/null || echo "未知")

    echo ""
    echo_info "版本 tag: $latest_tag"
    echo_info "当前指向: $old_commit"
    echo_info "将移至  : $latest_commit（远程 main 最新）"
    echo ""
    echo "将执行以下操作："
    echo "  1. 删除 GitHub release $latest_tag（连带旧资产）"
    echo "  2. 把 $latest_tag 移到远程 main 最新提交并重新推送"
    echo "  3. 触发全新构建（CI 使用新提交上的 workflow，产物为最新代码）"
    echo ""
    read -p "确认重新触发? (y/n): " confirm

    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo_info "已取消"
        return
    fi

    # 1. 删除已存在的 release 对象（否则新构建的 gh release create 会撞名失败）
    echo_info "删除 GitHub release $latest_tag..."
    gh release delete "$latest_tag" --repo "$REPO_NAME" --yes 2>/dev/null \
        || echo_warning "release $latest_tag 不存在或已删除，跳过"

    # 2. 本地 tag 移到远程 main 最新提交（-f 覆盖旧指向）
    if ! git tag -f "$latest_tag" "$remote_name/main"; then
        echo_error "本地 tag 移位失败"
        return 1
    fi

    # 3. 先删远程旧 tag 再推新（直接 force-push 更新已有 tag 不会触发 workflow）
    echo_info "删除远程旧 tag..."
    git push "$remote_name" --delete "$latest_tag" 2>/dev/null || echo_warning "远程 tag 可能不存在"

    echo_info "重新推送 tag: $latest_tag → $latest_commit"
    if ! git push "$remote_name" "refs/tags/$latest_tag"; then
        echo_error "tag 推送失败，构建未触发"
        return 1
    fi

    echo_success "已重新触发 GitHub Actions（基于最新代码 $latest_commit）!"
    echo_info "查看构建进度: https://github.com/$REPO_NAME/actions"
}

# 将本地 beta 分支远程推送到 main（全程不检出 main，本地只保留 beta 分支）
#
# 合并策略（按序判定）:
#   1. 远程 main 不存在            → 直接推送 beta 首建 main
#   2. beta 是远程 main 的祖先     → 无新内容，明确提示（不假成功）
#   3. 远程 main 是 beta 的祖先    → fast-forward 推送（零 merge commit，最常见路径）
#   4. 分叉                        → GitHub API merge；成功后把含 merge commit 的
#                                    main 回写到远程 beta（消除分叉，下次回到 ff 路径）
merge_beta_to_main() {
    echo ""
    echo "=== 推送 beta 内容到远程 main 分支 ==="
    echo ""

    # 检查远程仓库
    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        return 1
    fi

    # 校验本地 beta 分支存在
    if ! git show-ref --verify --quiet refs/heads/beta; then
        echo_error "本地未找到 beta 分支"
        return 1
    fi

    # 工作区必须干净，确保推送内容与本地提交状态一致
    if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
        echo_error "工作区有未提交的更改，请先提交或暂存 (git stash)"
        git status --short
        return 1
    fi

    # 拉取远程最新引用
    echo_info "拉取远程最新代码..."
    if ! git fetch "$remote_name" --prune; then
        echo_error "git fetch 失败"
        return 1
    fi

    # 场景 1: 远程 main 尚不存在 → 推送 beta 首建 main
    if ! git rev-parse --verify -q "refs/remotes/$remote_name/main" >/dev/null; then
        echo_info "远程 main 不存在，推送 beta 首建..."
        if git push "$remote_name" beta:main; then
            echo_success "远程 main 已创建并同步到 beta!"
            return 0
        fi
        echo_error "推送 main 失败，请检查远程仓库权限"
        return 1
    fi

    # 场景 2: beta 已被远程 main 包含 → 无新内容（merges API 对此返回 409，
    # 旧实现回退推送 Everything-up-to-date 后仍显示成功，造成「假成功」）
    if git merge-base --is-ancestor beta "refs/remotes/$remote_name/main"; then
        echo_info "远程 main 已包含 beta 全部提交，无需合并"
        return 0
    fi

    # 场景 3: fast-forward 可行（远程 main 是 beta 的祖先）→ 直接推送
    if git merge-base --is-ancestor "refs/remotes/$remote_name/main" beta; then
        echo_info "远程 main 落后于 beta，fast-forward 推送..."
        if git push "$remote_name" beta:main; then
            echo_success "远程 main 已同步到 beta!"
            return 0
        fi
        echo_error "fast-forward 推送失败，请检查远程仓库权限"
        return 1
    fi

    # 场景 4: 真分叉 → GitHub API 服务端合并
    if command -v gh &> /dev/null && gh auth status &> /dev/null && [[ "$REPO_NAME" == */* ]]; then
        # 先同步远程 beta，保证服务端合并包含本地最新内容
        echo_info "同步本地 beta 到远程 beta..."
        if ! git push "$remote_name" beta; then
            echo_error "推送 beta 失败（远程 beta 可能包含本地没有的提交），请先执行 git pull 同步 beta 分支"
            return 1
        fi
        echo_info "分支已分叉，调用 GitHub API 远程合并 beta -> main..."
        if merge_output=$(gh api -X POST "repos/$REPO_NAME/merges" -f base=main -f head=beta 2>&1); then
            echo_success "GitHub API 远程合并完成: beta 已合并到 main!"
            return 0
        fi
        if echo "$merge_output" | grep -qi "conflict"; then
            echo_error "远程合并存在冲突，无法自动完成，请在本地手动处理"
            return 1
        fi
        echo_error "GitHub API 合并失败: $merge_output"
        echo_info "分支已分叉且 API 合并失败，请手动处理（本地: git checkout main && git merge beta && git push && git checkout beta）"
        return 1
    fi

    echo_error "分支已分叉且未安装/登录 GitHub CLI，无法自动合并: brew install gh && gh auth login"
    return 1
}

# 本机 release 构建（公共主体）：dylib → 归位 → xcconfig ARCHS 覆盖 → Flutter 构建。
# 供菜单 8（构建并启动）与菜单 10（构建并打包 zip）复用；产物路径写入全局 LOCAL_APP_PATH
build_local_release() {
    # 前置检查：构建工具链可用
    if ! command -v cargo &> /dev/null; then
        echo_error "未安装 cargo（Rust 工具链），无法构建绑定包"
        return 1
    fi
    if ! command -v flutter &> /dev/null; then
        echo_error "未安装 Flutter 或未加入 PATH"
        return 1
    fi

    # 基座 FFI 静态库前置检查（vendor/ 不入 git；与 CI 下载解压口径对应）
    if [ ! -f native/fabric_flutter/vendor/libfabric_ffi.a ]; then
        echo_error "缺少 native/fabric_flutter/vendor/libfabric_ffi.a，请先执行 scripts/build_fabric_ffi.sh（或下载基座 fabric-ffi release 资产解压至 vendor/）"
        return 1
    fi

    # 本地开发环境兜底：xcode-select 指向 CLT 时 flutter 找不到 Xcode，
    # 显式指定 DEVELOPER_DIR（CI runner 无此问题）
    if [ -z "$DEVELOPER_DIR" ] && [ -d "/Applications/Xcode.app" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
        echo_info "已设置 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer"
    fi

    # 本机架构 → Rust triple 与 Xcode ARCHS（两者必须一致：
    # universal app 会按进程架构加载 dylib，架构不匹配运行时崩溃）
    local arch triple
    case "$(uname -m)" in
        arm64)  arch="arm64";  triple="aarch64-apple-darwin" ;;
        x86_64) arch="x86_64"; triple="x86_64-apple-darwin" ;;
        *)
            echo_error "不支持的本机架构: $(uname -m)"
            return 1
            ;;
    esac
    echo_info "本机架构: $arch ($triple)"

    # 第 1 步：绑定 crate dylib（vendor/ 静态链接基座 FFI，单仓自足，不跨仓构建）
    echo_info "构建绑定包 dylib（$triple）..."
    if ! cargo build --release -p fabric_flutter --target "$triple"; then
        echo_error "dylib 构建失败"
        return 1
    fi

    # 第 2 步：dylib 归位到 Bundle Framework phase 引用路径（pbxproj: ../target/release/）
    mkdir -p target/release
    cp "target/${triple}/release/libfabric_flutter.dylib" "target/release/libfabric_flutter.dylib"

    # 第 3 步：目标架构经 Release.xcconfig 追加覆盖（先清残留 ARCHS 行防累积）；
    # 函数返回时恢复 xcconfig 原状，避免污染工作区
    trap 'sed -i "" "/^ARCHS =/d" macos/Runner/Configs/Release.xcconfig' RETURN
    sed -i '' '/^ARCHS =/d' macos/Runner/Configs/Release.xcconfig
    echo "ARCHS = $arch" >> macos/Runner/Configs/Release.xcconfig

    echo_info "Flutter release 构建中（首次约数分钟）..."
    if ! flutter build macos --release; then
        echo_error "Flutter 构建失败"
        return 1
    fi

    # 产物校验
    LOCAL_APP_PATH="build/macos/Build/Products/Release/swallowdesk.app"
    if [ ! -d "$LOCAL_APP_PATH" ]; then
        echo_error "未找到构建产物: $LOCAL_APP_PATH"
        return 1
    fi
}

# 本地编译运行：本机 release 构建后直接启动（开发迭代快路径）
build_and_run_local() {
    echo ""
    echo "=== 本地编译运行（release 产物） ==="
    echo ""

    if ! build_local_release; then
        return 1
    fi

    # 启动产物（独立运行，非 flutter run 开发会话）
    echo_info "启动 $LOCAL_APP_PATH ..."
    open "$LOCAL_APP_PATH"
    echo_success "本地编译运行完成！产物位于 build/macos/Build/Products/Release/"
}

# 本地打包产物：本机 release 构建 → app 压缩 zip（不启动），
# 产物拷到其他 mac 真机测试用（无需走 tag 发布链）
build_local_package() {
    echo ""
    echo "=== 本地打包产物（app zip，不启动） ==="
    echo ""

    if ! build_local_release; then
        return 1
    fi

    local out
    out="$HOME/Downloads/swallowdesk-local-$(uname -m).zip"
    echo_info "打包 $LOCAL_APP_PATH → $out ..."
    (cd "$(dirname "$LOCAL_APP_PATH")" && zip -qry "$(basename "$out")" "$(basename "$LOCAL_APP_PATH")" \
        && mv "$(basename "$out")" "$out")
    echo_success "本地产物已就绪: $out（解压即跑；未签名，首次打开右键打开或 xattr -cr 解除 Gatekeeper）"
}

# 一键触发 CI 快产线并下载：gh workflow run dev-build.yml（不打 tag / 不建 Release）
# → 等待构建完成 → artifact 自动下载到 ~/Downloads/swallowdesk-dev-<run_id>/
# 平台选择：1 macOS arm64 / 2 macOS x86_64 / 3 Windows / 4 macOS arm64 + Windows
trigger_dev_build() {
    echo ""
    echo "=== 触发 CI 快产线并下载（不打 tag） ==="
    echo ""

    if ! command -v gh &> /dev/null; then
        echo_error "需要安装 GitHub CLI"
        echo "安装命令: brew install gh"
        return 1
    fi
    if ! gh auth status &> /dev/null; then
        echo_error "未登录 GitHub"
        echo "请运行: gh auth login"
        return 1
    fi

    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        return 1
    fi

    # 触发分支 = 当前分支（CI 构建该分支代码），必须已推送到远程
    current_branch=$(git branch --show-current)
    echo_info "触发分支: $current_branch（CI 构建远程该分支代码）"
    if ! git ls-remote --heads "$remote_name" "$current_branch" | grep -q "refs/heads/$current_branch"; then
        echo_error "当前分支 $current_branch 未推送到远程，无法触发构建（先执行菜单 1 推送）"
        return 1
    fi

    echo ""
    echo "选择测试平台:"
    echo "  1. macOS Apple Silicon (arm64)"
    echo "  2. macOS Intel (x86_64)"
    echo "  3. Windows x64"
    echo "  4. macOS arm64 + Windows x64（双平台）"
    read -p "请选择 (1-4): " platform_choice

    local macos_arch windows_flag
    case $platform_choice in
        1) macos_arch="arm64";   windows_flag="false" ;;
        2) macos_arch="x86_64";  windows_flag="false" ;;
        3) macos_arch="skip";    windows_flag="true" ;;
        4) macos_arch="arm64";   windows_flag="true" ;;
        *)
            echo_error "无效选择"
            return 1
            ;;
    esac

    # 基座 FFI tag（留空 = workflow 内 pinned 默认；基座发新版后可填新 tag 联调）
    read -p "基座 FFI tag (留空使用默认 pinned 版本): " ffi_tag_input

    echo ""
    echo_info "触发 dev-build（macOS=$macos_arch, Windows=$windows_flag）..."
    local wf_args=(-f "macos_arch=$macos_arch" -f "windows=$windows_flag")
    if [ -n "$ffi_tag_input" ]; then
        wf_args+=(-f "ffi_tag=$ffi_tag_input")
    fi
    if ! gh workflow run dev-build.yml --repo "$REPO_NAME" --ref "$current_branch" "${wf_args[@]}"; then
        echo_error "触发失败（确认远程 $current_branch 分支已含 dev-build.yml）"
        return 1
    fi

    # 触发后有注册延迟，轮询拿本次 run id
    echo_info "等待 run 注册..."
    local run_id=""
    for _ in 1 2 3 4 5 6; do
        sleep 3
        run_id=$(gh run list --repo "$REPO_NAME" --workflow=dev-build.yml \
            --branch "$current_branch" --event workflow_dispatch --limit 1 \
            --json databaseId --jq '.[0].databaseId' 2>/dev/null || echo "")
        [ -n "$run_id" ] && break
    done
    if [ -z "$run_id" ]; then
        echo_error "未获取到 run id，请到 https://github.com/$REPO_NAME/actions 查看"
        return 1
    fi
    echo_info "run id: $run_id"

    # 实时跟随构建进度（任一 job 失败则整体失败）
    echo_info "等待构建完成（实时进度）..."
    if ! gh run watch "$run_id" --repo "$REPO_NAME" --exit-status --interval 10; then
        echo_error "构建失败，查看日志: https://github.com/$REPO_NAME/actions/run/$run_id"
        return 1
    fi

    # 下载全部 artifact 到本地目录
    local dest="$HOME/Downloads/swallowdesk-dev-$run_id"
    echo_info "下载产物 → $dest ..."
    gh run download "$run_id" --repo "$REPO_NAME" -D "$dest"

    echo ""
    echo_success "快产线产物已下载:"
    find "$dest" -type f -exec ls -lh {} \;
    echo_info "macOS zip 解压即跑（未签名，首次打开右键打开或 xattr -cr）；Windows zip 解压后运行 swallowdesk.exe"
}

# 发布测试版：基于指定分支（默认 beta）打 v{版本}-beta.N tag 触发构建
# 产物在 GitHub Release 上标记为 Pre-release + 标题"测试版"；main 分支正式 tag 才是正式版
create_beta_release() {
    echo ""
    echo "=== 发布测试版（指定分支） ==="
    echo ""

    # 获取远程仓库名称
    remote_name=$(git remote 2>/dev/null | head -1)
    if [ -z "$remote_name" ]; then
        echo_error "未找到远程仓库"
        return 1
    fi
    echo_info "检测到远程仓库: $remote_name"

    # 分支选择（默认 beta）
    read -p "输入发布分支 (留空使用 beta): " branch
    if [ -z "$branch" ]; then
        branch="beta"
    fi

    # 纯远程操作（2026-12-08 用户要求与菜单 2 同口径：不切本地分支、不 fetch、不改本地任何内容），
    # 发布基准 = 远程分支最新提交
    branch_sha=$(git ls-remote "$remote_name" "refs/heads/$branch" 2>/dev/null | awk '{print $1}')
    if [ -z "$branch_sha" ]; then
        echo_error "远程 $remote_name 不存在分支: $branch"
        return 1
    fi
    echo_info "发布基准: $remote_name/$branch@$branch_sha"

    # 版本号来源：远程最新正式 tag（v*.*.*）。纯远程口径下 ls-remote 无分支拓扑信息，
    # 取远程全部正式 tag 最大值——服务端 merge 模型下（正式 tag 打在 main、beta 领先 main）
    # 该值即分支可达的最大正式 tag；glob 末尾 * 会连带匹配 -beta.N 预发布后缀
    # （sort -V 又把它排在正式 tag 之后，曾致推荐 v1.0.3-beta.1-beta.1 被格式校验拒绝），
    # 须显式过滤仅留纯正式 tag；无正式 tag 时回退远程分支的 pubspec 版本
    base_tag=$(git ls-remote --tags "$remote_name" 'refs/tags/v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null | \
        grep -v '\^{}' | sed 's|.*refs/tags/||' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)
    if [ -n "$base_tag" ]; then
        base_version="${base_tag#v}"
    else
        base_version=$(gh api "repos/$REPO_NAME/contents/pubspec.yaml?ref=$branch" \
            -H "Accept: application/vnd.github.raw" 2>/dev/null | \
            grep -m1 '^version' | \
            sed -E 's/.*version:[[:space:]]*"?([^"+[:space:]]+).*/\1/' || echo "")
        if [ -z "$base_version" ]; then
            echo_error "远程 $branch 无正式 tag 且 pubspec 版本读取失败"
            return 1
        fi
        echo_warning "分支 $branch 无正式版本 tag，回退远程 pubspec 版本: $base_version"
    fi

    # 推荐 tag：远程已存在的最大 beta 序号 + 1（ls-remote 只读远程，不动本地 tag）
    max_n=$(git ls-remote --tags "$remote_name" "refs/tags/v${base_version}-beta.*" 2>/dev/null | \
        grep -v '\^{}' | sed 's|.*refs/tags/||' | sed -E 's/.*-beta\.([0-9]+)$/\1/' | \
        grep -E '^[0-9]+$' | sort -n | tail -1)
    if [ -z "$max_n" ]; then
        max_n=0
    fi
    recommended_tag="v${base_version}-beta.$((max_n + 1))"

    echo ""
    echo_info "推荐测试版 tag: $recommended_tag"
    echo ""
    read -p "输入测试版 tag (留空使用推荐): " new_tag
    if [ -z "$new_tag" ]; then
        new_tag="$recommended_tag"
    fi

    # 格式校验（语义化预发布版本）
    if ! [[ "$new_tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-beta\.[0-9]+$ ]]; then
        echo_error "tag 格式错误，请使用 v*.*.*-beta.N 格式 (如 v0.1.3-beta.1)"
        return 1
    fi

    # 远程已存在检查（测试版不做删除重发，换新序号即可）
    if git ls-remote --tags "$remote_name" "refs/tags/${new_tag}" | grep -q "refs/tags/${new_tag}$"; then
        echo_error "远程已存在 tag: $new_tag，请换一个序号"
        return 1
    fi

    echo ""
    echo_info "将基于远程 $remote_name/$branch@${branch_sha:0:7} 创建测试版 tag: $new_tag（本地无任何改动）"
    read -p "确认发布? (y/n): " confirm
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo_info "已取消发布"
        return
    fi

    echo ""
    # 纯远程打 tag（同菜单 2）：GitHub API 服务端创建指向远程分支最新提交的 lightweight tag
    echo_info "创建远程 tag: $new_tag → $branch_sha"
    if ! gh api -X POST "repos/$REPO_NAME/git/refs" \
        -f "ref=refs/tags/$new_tag" -f "sha=$branch_sha"; then
        echo_error "远程 tag 创建失败（gh 认证或权限问题?）"
        return 1
    fi

    echo_success "已创建测试版 $new_tag 并推送!"
    echo ""
    echo_info "GitHub Actions 将自动构建，产物将标记为测试版 (Pre-release)"
    echo_info "查看构建进度: https://github.com/$REPO_NAME/actions"
}

# 主菜单
show_menu() {
    echo ""
    echo "╔══════════════════════════════════════════════════╗"
    echo "║          Swallowdesk 发布工具 v1.0              ║"
    echo "╠══════════════════════════════════════════════════╣"
    echo "║  1. 提交代码到 GitHub (main 分支)                ║"
    echo "║  2. 发布新版本 (创建 tag 触发 GitHub Actions)    ║"
    echo "║  3. 下载最新版本                                ║"
    echo "║  4. 清除 Actions                               ║"
    echo "║  5. 删除 Tag                                   ║"
    echo "║  6. 重新发布最新版本 (tag 移到最新代码)          ║"
    echo "║  7. 推送 beta 内容到远程 main 分支               ║"
    echo "║  8. 本地编译运行（release 产物）                 ║"
    echo "║  9. 发布测试版 (指定分支, 默认 beta)             ║"
    echo "║ 10. 本地打包产物 zip (真机测试, 不启动)          ║"
    echo "║ 11. 一键触发 CI 快产线并下载 (不打 tag)          ║"
    echo "║  0. 退出                                         ║"
    echo "╚══════════════════════════════════════════════════╝"
    echo ""
}

# 主程序
main() {
    check_git_status

    while true; do
        show_menu
        read -p "请选择操作 (0-11): " choice

        case $choice in
            1)
                push_to_github
                ;;
            2)
                create_release
                ;;
            3)
                download_latest
                ;;
            4)
                clean_actions
                ;;
            5)
                delete_tag
                ;;
            6)
                rerun_latest_action
                ;;
            7)
                merge_beta_to_main
                ;;
            8)
                build_and_run_local
                ;;
            9)
                create_beta_release
                ;;
            10)
                build_local_package
                ;;
            11)
                trigger_dev_build
                ;;
            0)
                echo_info "再见!"
                exit 0
                ;;
            *)
                echo_error "无效选择，请输入 0-11"
                ;;
        esac

        echo ""
        read -p "按 Enter 继续..." dummy
    done
}

# 仅在直接执行时进入交互主循环；被 source（测试）时不启动
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main
fi
