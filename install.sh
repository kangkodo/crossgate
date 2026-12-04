#!/bin/sh
# 사용법: install.sh [--ref 태그 | --dev] [--downgrade] <프로젝트 경로>
#         install.sh --workspace <작업공간 경로>   (git이 아닌 루트 + 저장소 여러 개, PM 모드)
#         install.sh --global   (전역 스킬 /crossgate-setup 을 ~/.claude/skills 에 설치)
# 킷을 프로젝트의 .crossgate/kit/ 에 설치하거나 업그레이드한다.
# 기본은 최신 태그에서 설치한다(원본의 작업 중 변경이 섞이지 않게). --dev 는 작업 트리를 그대로 설치한다(시험용).
# v로 시작하는 태그는 그 태그의 VERSION 파일과 같아야 하고, 설치된 것보다 낮은 버전은 --downgrade 없이는 깔지 않는다
# (태그를 받아오지 않은 오래된 원본에서 올리다가 조용히 옛 버전이 깔리지 않게).
# 설치 뒤 MANIFEST.sha256 으로 복사본을 봉인한다. 프로젝트 설정(.crossgate/config.json)은 없을 때만 만든다.
set -eu
KIT=$(cd "$(dirname "$0")" && pwd)
REF=""
DEV=0
WS=0
DOWN=0
# 사전 점검: 설치에 쓰는 것(git, python3 3.9 이상)은 없으면 멈추고, 실행 때 쓰는 것은 알리기만 한다
# (CI나 다른 컴퓨터에서 쓸 킷을 여기서 설치할 수도 있다).
stop() { echo "설치 중단: $1 ($2)" >&2; exit 1; }
command -v git >/dev/null 2>&1 || stop "git이 없습니다" "https://git-scm.com/downloads"
python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' >/dev/null 2>&1 || stop "python3 3.9 이상이 필요합니다" "https://www.python.org/downloads/"
command -v claude >/dev/null 2>&1 || echo "주의: claude(Claude Code)가 없습니다. Master와 검수에 필요합니다 (https://claude.com/claude-code)"
command -v codex >/dev/null 2>&1 || echo "주의: codex(Codex CLI)가 없습니다. 개발·QA에 필요하고 설치 뒤 로그인해야 합니다 (https://github.com/openai/codex)"
command -v sandbox-exec >/dev/null 2>&1 || echo "주의: sandbox-exec(macOS)가 없어 probe가 거부됩니다. 쓰려면 config.json의 probe.sandbox를 false로 둡니다(샌드박스 없이 돈다)."
if [ "${1:-}" = "--global" ]; then
  G="$HOME/.claude/skills/crossgate-setup"
  mkdir -p "$G"
  sed "s|{{KIT}}|$KIT|g" "$KIT/claude/global/crossgate-setup/SKILL.md" > "$G/SKILL.md"
  echo "전역 스킬 설치: $G/SKILL.md (/crossgate-setup, 원본 $KIT)"
  echo "다음: 프로젝트 폴더에서 Claude Code를 열고 /crossgate-setup 을 입력하세요."
  exit 0
fi
while [ $# -gt 1 ]; do
  case "$1" in
    --ref) REF=$2; shift 2 ;;
    --dev) DEV=1; shift ;;
    --workspace) WS=1; shift ;;
    --downgrade) DOWN=1; shift ;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
  esac
done
DEST=$(cd "${1:?사용법: install.sh [--ref 태그 | --dev] <프로젝트 경로>}" && pwd)
[ "$WS" = 1 ] || git -C "$DEST" rev-parse --show-toplevel >/dev/null

SRC=$(mktemp -d)
trap 'rm -rf "$SRC"' EXIT
if [ "$DEV" = 1 ]; then
  cp -R "$KIT/CROSSGATE.md" "$KIT/VERSION" "$KIT/roles" "$KIT/templates" "$KIT/bin" "$KIT/claude" "$SRC/"
  SOURCE="dev (작업 트리)"
else
  [ -n "$REF" ] || REF=$(git -C "$KIT" describe --tags --abbrev=0)
  git -C "$KIT" archive "$REF" CROSSGATE.md VERSION roles templates bin claude | tar -x -C "$SRC"
  SOURCE="$REF ($(git -C "$KIT" rev-parse --short "$REF^{commit}"))"
fi
VERSION=$(cat "$SRC/VERSION")
case "$REF" in
  v[0-9]*) [ "v$VERSION" = "$REF" ] || { echo "태그 $REF 의 VERSION 파일은 $VERSION 입니다. 태그와 VERSION이 어긋난 릴리스는 설치하지 않습니다." >&2; exit 1; } ;;
esac
OLD=$(cat "$DEST/.crossgate/kit/VERSION" 2>/dev/null || true)
if [ "$DOWN" = 0 ] && [ -n "$OLD" ] && python3 - "$OLD" "$VERSION" <<'PY'
import re, sys
old, new = sys.argv[1:3]
numeric = all(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v) for v in (old, new))
sys.exit(0 if numeric and tuple(map(int, new.split("."))) < tuple(map(int, old.split("."))) else 1)
PY
then
  echo "설치된 버전($OLD)보다 낮은 버전($VERSION)입니다. 원본의 태그가 오래됐을 수 있습니다(원본에서 git fetch --tags). 그래도 낮추려면 --downgrade 를 붙이세요." >&2
  exit 1
fi

# 0.1.x(옛 이름 ai-pipeline-kit)에서 올라오는 프로젝트: .pipeline → .crossgate 이전
if [ -d "$DEST/.pipeline" ]; then
  python3 - "$DEST" <<'PY'
import json, re, shutil, sys
from pathlib import Path
d = Path(sys.argv[1]); old, new = d / ".pipeline", d / ".crossgate"
new.mkdir(exist_ok=True)
if (old / "config.json").exists() and not (new / "config.json").exists():
    cfg = json.loads((old / "config.json").read_text(encoding="utf-8"))
    cfg["protected"] = [p.replace(".pipeline/", ".crossgate/") for p in cfg.get("protected", [])]
    (new / "config.json").write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
if (old / "current-run").exists():
    shutil.move(str(old / "current-run"), str(new / "current-run"))
shutil.rmtree(old)
shutil.rmtree(d / ".claude/skills/pipeline", ignore_errors=True)
(d / ".claude/agents/pipeline-reviewer.md").unlink(missing_ok=True)
for name in ("AGENTS.md", "CLAUDE.md"):
    f = d / name
    if f.exists():
        t = re.sub(r"\n*<!-- ai-pipeline-kit:start -->.*?<!-- ai-pipeline-kit:end -->\n?", "\n", f.read_text(encoding="utf-8"), flags=re.S)
        t = t.replace("`pipeline deploy`", "`crossgate deploy`")
        f.write_text(t.rstrip("\n") + "\n", encoding="utf-8")
g = d / ".gitignore"
if g.exists():
    g.write_text(g.read_text(encoding="utf-8").replace("# ai-pipeline-kit", "# crossgate").replace(".pipeline/current-run", ".crossgate/current-run"), encoding="utf-8")
for wf in (d / ".github/workflows").glob("*.yml"):
    t = wf.read_text(encoding="utf-8")
    if ".pipeline/kit/bin/pipeline" in t:
        wf.write_text(t.replace(".pipeline/kit/bin/pipeline", ".crossgate/kit/bin/crossgate"), encoding="utf-8")
print("이전: .pipeline → .crossgate (설정·현재 실행·안내 단락·.gitignore·CI 경로)")
PY
fi

rm -rf "$DEST/.crossgate/kit"
mkdir -p "$DEST/.crossgate/kit"
cp -R "$SRC/CROSSGATE.md" "$SRC/VERSION" "$SRC/roles" "$SRC/templates" "$SRC/bin" "$DEST/.crossgate/kit/"
# /crossgate 스킬과 검수 에이전트는 두 모드 모두 깐다. 작업공간(PM 모드)은 안내 단락·.gitignore·CI를 건드리지 않는다.
mkdir -p "$DEST/.claude/skills/crossgate" "$DEST/.claude/agents"
cp "$SRC/claude/skills/crossgate/SKILL.md" "$DEST/.claude/skills/crossgate/SKILL.md"
cp "$SRC/claude/agents/crossgate-reviewer.md" "$DEST/.claude/agents/crossgate-reviewer.md"
# 봉인은 설치기가 직접 쓴다(옛 태그의 CLI에는 verify가 없을 수 있음). 형식은 bin/crossgate의 verify_kit과 같다.
python3 - "$DEST/.crossgate/kit" "$SOURCE" <<'PY'
import hashlib, sys
from pathlib import Path
base, source = Path(sys.argv[1]), sys.argv[2]
files = sorted(str(p.relative_to(base)) for p in base.rglob("*")
               if p.is_file() and p.name not in {"MANIFEST.sha256", ".DS_Store"} and "__pycache__" not in p.parts)
lines = [f"# source: {source}"] + [f"{hashlib.sha256((base / f).read_bytes()).hexdigest()}  {f}" for f in files]
(base / "MANIFEST.sha256").write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

if [ ! -f "$DEST/.crossgate/config.json" ]; then
  if [ "$WS" = 1 ]; then
    cp "$SRC/templates/config.workspace.json" "$DEST/.crossgate/config.json"
    echo "만듦: .crossgate/config.json (PM 모드. repos 에 저장소별 gate·protected 를 적으세요)"
  else
    cp "$SRC/templates/config.json" "$DEST/.crossgate/config.json"
    echo "만듦: .crossgate/config.json (gate·forbidden·deploy를 프로젝트에 맞게 고치세요)"
  fi
fi
if [ "$WS" = 0 ]; then

python3 - "$DEST" "$SRC/templates/agents-snippet.md" <<'PY'
import re, sys
from pathlib import Path
dest, template = Path(sys.argv[1]), Path(sys.argv[2])
snippet = template.read_text(encoding="utf-8")
pattern = re.compile(r"<!-- crossgate:start -->.*?<!-- crossgate:end -->", re.S)
for name in ("AGENTS.md", "CLAUDE.md"):
    path = dest / name
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    if pattern.search(text):
        text = pattern.sub(lambda match: snippet.rstrip("\n"), text)
        action = "갱신"
    else:
        text += ("\n" if path.exists() else "") + snippet
        action = "추가"
    path.write_text(text, encoding="utf-8")
    print(f"{action}: {name} 에 파이프라인 안내")
PY

touch "$DEST/.gitignore"
if ! grep -q "# crossgate" "$DEST/.gitignore"; then
  { echo; cat "$SRC/templates/gitignore-snippet"; } >> "$DEST/.gitignore"
  echo "추가: .gitignore 항목"
fi
# 이전 버전 설치본에는 local.json 줄이 없다
grep -q "^.crossgate/local.json$" "$DEST/.gitignore" || printf '.crossgate/local.json\n' >> "$DEST/.gitignore"
grep -Fxq '.crossgate/worktrees/' "$DEST/.gitignore" || printf '.crossgate/worktrees/\n' >> "$DEST/.gitignore"
# 문서를 Obsidian으로 볼 때 생기는 설정 폴더가 승인 기록(커밋되지 않은 변경 검사)을 막지 않게
grep -q "^.obsidian/$" "$DEST/.gitignore" || printf '.obsidian/\n' >> "$DEST/.gitignore"

if [ ! -f "$DEST/.github/workflows/crossgate.yml" ]; then
  echo "참고: CI 검사는 templates/crossgate.yml 을 .github/workflows/ 에 복사해서 켭니다(대상 브랜치 확인 후)."
fi
fi
# 이 컴퓨터에서 원본이 어디 있는지 기록한다(업그레이드 때 씀). 컴퓨터마다 다르고 개인 경로가 들어가므로
# git이 무시하는 .crossgate/local.json 에만 둔다. 0.2.1이 config.json에 넣은 값은 여기로 옮긴다.
# config의 kit_version 은 설치한 버전으로 맞춘다(템플릿 값이나 업그레이드 전 값이 남지 않게).
python3 - "$DEST/.crossgate" "$KIT" "$(git -C "$KIT" remote get-url origin 2>/dev/null || true)" "$VERSION" <<'PY'
import json, sys
from pathlib import Path
base, kit, remote, version = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
cfg = base / "config.json"
c = json.loads(cfg.read_text(encoding="utf-8"))
c["kit_version"] = version
c.pop("kit_source", None)
c.pop("kit_remote", None)
cfg.write_text(json.dumps(c, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
local = {"kit_source": kit}
if remote:
    local["kit_remote"] = remote
(base / "local.json").write_text(json.dumps(local, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY
[ "$WS" = 1 ] && echo "참고: 루트에서 연 세션에서 /crossgate 를 부르면 Master가 됩니다. 작업공간 규칙(AGENTS.md 등)에서 /crossgate 와 .crossgate/kit/CROSSGATE.md 를 가리키세요."
echo "설치 완료: crossgate $VERSION [$SOURCE] → $DEST (봉인: .crossgate/kit/MANIFEST.sha256)"
python3 - "$DEST/.crossgate/config.json" "$SRC/templates" "$WS" <<'PY'
import json, sys
from pathlib import Path
cfg = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
name = "config.workspace.json" if sys.argv[3] == "1" else "config.json"
template = json.loads((Path(sys.argv[2]) / name).read_text(encoding="utf-8"))
# discussion을 포함해 템플릿의 새 최상위 항목을 같은 방식으로 안내한다.
missing = [key for key in template if key not in cfg]
if missing:
    print("설정에 없는 새 항목(기본값으로 동작): " + ", ".join(missing))
PY
