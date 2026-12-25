package main

import (
	"runtime"

	"github.com/chenhg5/linker/internal/i18n"
)

// doubleClickText says that this is the command-line tool, and which file
// is the app.
func doubleClickText(l i18n.Lang) string {
	file := "Linker_<version>_windows_" + runtime.GOARCH + ".exe"
	const url = "https://github.com/chenhg5/linker/releases/latest"
	return i18n.Pick(l,
		"This is Linker's command-line tool. It has no window of its own.\n\n"+
			"For the Linker app, download this file and open it (no unzipping):\n  "+file+"\n  "+url+"\n\n"+
			"To use this tool, run it in a terminal (PowerShell), for example: linker --help\n\n"+
			"Press Enter to close.",
		"这是 Linker 的命令行工具，没有界面。\n\n"+
			"想用 Linker 桌面版，请下载下面这个文件，直接打开即可（不用解压）：\n  "+file+"\n  "+url+"\n\n"+
			"要用这个命令行工具，请在终端（PowerShell）里运行，例如：linker --help\n\n"+
			"按回车键关闭。",
		"這是 Linker 的命令列工具，沒有介面。\n\n"+
			"想用 Linker 桌面版，請下載下面這個檔案，直接開啟即可（不用解壓縮）：\n  "+file+"\n  "+url+"\n\n"+
			"要用這個命令列工具，請在終端機（PowerShell）裡執行，例如：linker --help\n\n"+
			"按 Enter 鍵關閉。")
}
