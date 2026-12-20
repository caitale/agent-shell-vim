vim9script
# probe_quickui.vim — vim-quickui 在本项目目标环境下的实测
#   环境：vim9script 调用方 + Vim 9.2 + headless
#   场景取自 ACP 客户端的真实需求：权限确认 / 单选列表 / 单行输入
# 跑法（照 vim-quickui AGENTS.md 的认证参数）:
#   vim -u NONE -N --noplugin -n -i NONE -es -S research/uikit/probe_quickui.vim
# 依赖：vim-quickui 的克隆（不入库）——脚本自己按所在目录找，见下方 candidates
# 结果文件：/tmp/quickui_probe_result.txt
#
# ============ 结论速览（2026-12-20 实测，Vim 9.2.1547） ============
#   ✓ 单次调用的阻塞式控件（confirm#open / input#open）在 headless 下正常：
#     返回值正确、取消路径正确、vim9 脚本顶层 / def 里都能直接调
#   ✓ 窗口底层链路（popup_create → 语法高亮 → redraw → close）正常
#   ✗ **同一进程内连续打开多个控件不稳定**：第二个控件可能不返回
#     （静默、exit 0 或 1、无报错）。位置随启动参数变化——加 -V 都会改变结果，
#     是时序依赖。排空 typeahead 无效。
#     → 推断为上一个弹窗的关窗回调延迟触发，掉进下一次调用的栈里
#       （已在 listbox 上直接观察到同款现象：关窗回调落进 input 的调用栈，E119）
#   ✗ 回调式控件（listbox#open）不阻塞：回调要等主循环处理完预置键才触发，
#     headless 脚本一结束 Vim 就退出，timer 来不及收结果
#   ？真终端（有 UI）下连续调用是否正常——**未验证**（无头环境开不了终端）
#
# ============ 量化（同一条命令重复跑，2026-12-20） ============
#   单次调用：10/10 稳定全过（--not-a-term -es 与 -es 各 5 次）
#   连续两次：0/16 返回      （两种模式各 8 次）
#   → 不是间歇，是确定性的：headless 下同一进程里阻塞控件只能可靠开一次
#
# ============ 对本项目的意义 ============
#   - 真实使用场景（有终端、一次一个弹窗）大概率没问题——但这一点没有实证
#   - **自动化测试会是硬伤**：本项目的权限确认 / 会话选择都要在 headless
#     测试里驱动，连续弹窗不稳定意味着测试会间歇红
#   - 现有 popup 组件层（uikit.vim）12/12 稳定，且是为本项目量身写的
#
# ============ 调试教训（全部实证，每条都栽过） ============
#   - 选项串里的 \n 必须用双引号：单引号里是字面的「反斜杠 n」→ 切不出按钮
#     → 内部循环退不出来 → 静默不返回。曾把这个假象误判成「vim9 顶层不能调
#     阻塞控件」——实测顶层 / def / legacy 三处都正常。**别把探针 bug 当库的限制。**
#   - vim9 里 #{…} 不是字典字面量，# 开头是注释（E1170）
#   - 给 legacy 函数传的选项字典先落变量、标 dict<any>，别内联（E1069）
#   - 以上错在 -es 下都会被吞成「静默中断」——先加进度标记定位，别猜
#   - 阻塞式与回调式控件不要在同一段里串行
#   - vim-quickui 自带测试一半是 CRLF，-es 下不自动识别 → 用 tr -d '\r' 转一份再跑

# 定位 vim-quickui 的克隆：按「本脚本所在目录」推，不依赖当前工作目录。
# 两种布局都试——原仓库的 .workbuddy/refs/ 与导出包的 reference/
# here = <root>/research/uikit；仓库根 = here 的上两级
var here = fnamemodify(expand('<sfile>'), ':h')
var root = fnamemodify(here, ':h:h')
var candidates = [
  root .. '/.workbuddy/refs/vim-quickui',
  root .. '/reference/vim-quickui',
]
var quickui_root = ''
for c in candidates
  if isdirectory(c)
    quickui_root = c
    break
  endif
endfor
if quickui_root == ''
  echoerr 'probe_quickui: 找不到 vim-quickui 的克隆（试过：' .. join(candidates, ' ; ') .. '）'
  cquit!
endif
execute 'set rtp^=' .. quickui_root
runtime plugin/quickui.vim

var rows: list<string> = []
def Check(name: string, cond: bool)
  add(rows, (cond ? 'PASS ' : 'FAIL ') .. name)
enddef

# 只测「单次调用」——这是稳定可复现的部分。连续调用不稳定是本探针的结论之一，
# 不作为断言（会间歇红），见文件头。
var picked = -1

def RunOnce()
  # ① 权限确认：ACP request_permission 的「允许一次 / 拒绝」
  feedkeys('y', 't')
  var choice = quickui#confirm#open('Allow this tool call?', "&Yes\n&No", 2)
  Check('Q01 confirm#open：按 y → 返回 1', choice == 1)
  Check('Q02 vim9 def 里可直接调用 quickui# 函数', type(choice) == v:t_number)
enddef

RunOnce()
writefile(rows, '/tmp/quickui_probe_result.txt')
qa!
