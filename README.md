# 🧼 Cốc Cốc Debloat

Mục tiêu: làm sạch các thành phần không cần thiết, tối ưu hiệu năng, bảo vệ quyền riêng tư và giữ cấu hình mở để dễ dàng tùy chỉnh theo nhu cầu cá nhân.

---

# Các tính năng đã tắt hoặc điều chỉnh

| Tính năng | Trạng thái |
|----------|------------|
| Tiện ích mặc định (Từ Điển, Rủng Rỉnh...) | Đã gỡ bỏ |
| Trợ lý AI tích hợp (`CocCocAskAi`) | Đã ẩn / vô hiệu hóa |
| Quảng cáo Sidebar (`Sidebar Ad Icons`) | Đã tắt |
| Cốc Cốc built-in adblock | Đã tắt |
| Side Panel & Split View | Đã tắt |
| Passwords Manager | Đã tắt |
| Extension Tab mới (New Tab) | Thay thế bằng trang trắng sạch không quảng cáo |
| Extension Google Search Clean | Tự động cài đặt, thay thế tìm kiếm mặc định sang Google (chế độ Web, lọc AI Overview & URL tracking) |
| Extension uBlock Origin Lite | Thay thế Cốc Cốc built-in adblock, cấu hình chế độ lọc mặc định `Complete`, bật sẵn danh sách `vn: ABPVN List`, luôn thêm vào danh sách chặn quảng cáo/popup của Cốc Cốc Savior |
| `CocCocCrashHandler` (tiến trình nền) | Không cài |
| `CocCocUpdate` (tự động cập nhật) | Không cài, tự động chặn hộp thoại báo trình duyệt quá cũ (`OutdatedUpgradeBubble`) |
| Tự động khởi động cùng Windows | Đã tắt |
| Gửi dữ liệu về máy chủ Google/Cốc Cốc | Hầu hết đã bị vô hiệu hóa |
| Quyền riêng tư | Thiết lập ở mức cao:<br> - Tắt cookie bên thứ ba<br> - Tắt thông báo<br> - Tắt định vị & cảm biến chuyển động<br> - Có thể cài thêm Canvas Blocker nếu muốn tăng cường ẩn danh |
| DNS mặc định | Google DNS |
| Tính năng tiết kiệm RAM | Sử dụng chế độ Balanced memory savings |
| About Cốc Cốc | Ẩn trạng thái cập nhật và thêm thông tin Powered by Cốc Cốc Debloat liên kết tới dự án |

---

# ⚙️ Cách cài đặt / cập nhật

### Chạy script PowerShell

> ⚠️ Yêu cầu chạy PowerShell với quyền **Administrator**

Cốc Cốc Debloat được cài đặt trực tiếp qua Omaha API (hỗ trợ chọn bản **x64** hoặc **x86**), không dùng bộ cài mặc định, giúp hạn chế các lỗi cài đặt [không thành công](https://www.facebook.com/groups/CocCocGroup/posts/2356258015130605).

```powershell
irm https://go.bibica.net/coccoc | iex
```

- Chạy lại lệnh trên mỗi khi cần cập nhật lên phiên bản mới nhất *(các tùy chỉnh cá nhân của bạn trên trình duyệt và uBlock Origin Lite đều được giữ nguyên)*.
- Nếu bạn dùng Windows 7/8 thì nên tải bản Portable [109.0.5414.132](https://github.com/bibicadotnet/coccoc-portable/releases/tag/coccoc-portable-x64_109.0.5414.132_v1.0.5) để dùng tiện hơn, không cần cài đặt.

### Chặn Cốc Cốc Savior popup/ads

Cốc Cốc Savior là công cụ tải video rất mạnh được Cốc Cốc duy trì nhiều năm, nhưng thi thoảng hiện một số popup/quảng cáo gây phiền.

- **Mặc định trên bản cài mới:** Script đã tự động tích hợp sẵn bộ lọc này vào **uBlock Origin Lite** ngay từ lần khởi chạy đầu tiên và kiểm tra ở tất cả các lần cài đặt sau đó
- **Thêm thủ công:** mở Dashboard của uBlock Origin Lite → tab **Filter lists** → Import thêm đường dẫn sau:

```text
https://filters.bibica.net/coc-coc-savior.txt
```

- Hoặc thêm 4 rule vào mục **Custom filters**:

```text
##savior-host
###mobile-wrapper
###onboard-nmp
###onboard-yaa
```

### Thay thế tìm kiếm mặc định

Cốc Cốc Debloat tự động cài đặt extension [Google Search Clean](https://github.com/bibicadotnet/Google-Search-Clean) để đặt Google làm công cụ tìm kiếm mặc định (mở thẳng tab Web `udm=14`, lược bỏ AI Overview và dọn tham số theo dõi trên URL).

> 💡 **Lưu ý ở lần mở trình duyệt đầu tiên:** Cốc Cốc sẽ hiển thị một hộp thoại nhỏ hỏi xác nhận việc thay đổi công cụ tìm kiếm mặc định, hãy bấm **Keep it (Giữ thay đổi)** để kích hoạt.

---

# 🧑‍💼 Tạo profile riêng biệt

- Có thể tạo nhiều shortcut profile độc lập (hỗ trợ tùy chọn thư mục lưu trữ riêng) cho từng mục đích sử dụng (ví dụ: làm việc, học tập, giải trí).

### Phương pháp 1: Chạy script PowerShell

```powershell
irm https://go.bibica.net/coccoc-profile | iex
```

### Phương pháp 2: Thêm tham số vào shortcut

Thêm đoạn sau vào cuối mục `Target` trong Properties của shortcut:

```text
--user-data-dir="C:\Private\coccoc_lamviec"
```

> 📁 Đường dẫn `C:\Private\coccoc_lamviec` là thư mục lưu trữ dữ liệu người dùng độc lập.

---

### Đường dẫn pin shortcut profile

```text
%AppData%\Microsoft\Internet Explorer\Quick Launch\User Pinned\ImplicitAppShortcuts
```

---

## 🌐 Thiết lập trình duyệt mặc định (cho profile tùy chỉnh)

1. Lưu bất kỳ trang web nào về máy dưới dạng file `.html` (nhấn `Ctrl + S` trên trình duyệt → chọn định dạng **Webpage, complete**).
2. Mở thư mục chứa file `.html` vừa lưu.
3. Chuột phải vào file đó → chọn **Open with (Mở bằng)** → **Choose another app (Chọn ứng dụng khác)**.
4. Đánh dấu chọn vào ô **Always use this app to open .html files**.
5. Trong danh sách ứng dụng, chọn đúng shortcut profile bạn muốn đặt làm mặc định (ví dụ: `coccoc_lamviec`, nếu đã đăng ký qua script).
6. Bấm **Open** để hoàn tất.

> 🧠 **Lưu ý:** Do giới hạn bảo mật của Windows 10/11, không thể đặt trình duyệt mặc định hoàn toàn bằng script mà cần thao tác thủ công một lần như trên.
