# Bộ công cụ Fine-tune `YOLO26m-VN` (86 lớp vật cản đường phố Việt Nam)

Bộ toolkit này giữ nguyên toàn bộ **80 lớp COCO gốc (`0..79`)** và mở rộng thêm **6 vật cản đặc thù với người khiếm thị Việt Nam (`80..85`)**, khớp 1:1 với bảng lớp `app/lib/engine/classes_vn_street.dart` trong ứng dụng Flutter:

| ID | Key YAML / Dart | Tên cảnh báo tiếng Việt | Ý nghĩa an toàn |
|---:|---|---|---|
| `80` | `stairs` | `cầu thang` | Bậc thềm cao, cầu thang lên xuống |
| `81` | `pothole` | `ổ gà` | Ổ gà, nắp/miệng hố ga vỡ, sụt lún mặt đường |
| `82` | `utility_pole` | `cột điện` | Cột điện, trụ đèn giữa vỉa hè |
| `83` | `traffic_cone` | `cọc tiêu` | Cọc tiêu nhựa cam cảnh báo đoạn đường nguy hiểm |
| `84` | `barrier` | `rào chắn` | Rào chắn tôn/sắt công trình đang thi công |
| `85` | `glass_door` | `cửa kính` | Cửa kính trong suốt / vách kính dễ va chạm |

---

## Quy trình 4 bước (khuyến nghị chạy huấn luyện trên GPU / Google Colab T4 hoặc L4)

### Bước 1: Thu thập ~2.000–3.000 ảnh gắn nhãn
Bạn có thể kết hợp **ảnh tự chụp bằng điện thoại tại Việt Nam** (với góc cầm ngang ngực người khiếm thị, cả ban ngày và ban đêm) và các tập dữ liệu công khai định dạng YOLO trên Roboflow Universe cho từng lớp:
- `pothole` / `manhole` (ổ gà, hố ga)
- `stairs` / `staircase` (cầu thang, bậc thềm)
- `traffic cone` (cọc tiêu)
- `construction barrier` / `barricade` (rào chắn)
- `utility pole` / `electric pole` (cột điện)
- `glass door` (cửa kính)

### Bước 2: Gộp nhãn + tự động chống quên COCO 80 lớp
```bash
python tool/vn_street_finetune/prepare_vn_dataset.py \
  --sources path/to/roboflow_potholes path/to/vn_stairs path/to/vn_street_photos \
  --out data/vn_street
```
Script tự động:
1. Ánh xạ đồng nghĩa (ví dụ `staircase -> 80`, `manhole -> 81`, `electric_pole -> 82`...).
2. Chạy `yolo26m.pt` để gắn nhãn phụ trợ COCO 80 (`person`, `motorcycle`, `car`, `dog`...) cho ảnh mới nhằm tránh hiện tượng quên nhãn cũ (*catastrophic forgetting*).
3. Chia đều `80% train / 15% val / 5% test` và thống kê số lượng từng lớp.

### Bước 3: Huấn luyện 2 giai đoạn & xuất ONNX End-to-End `[1, 300, 6]`
```bash
python tool/vn_street_finetune/train_yolo26m_vn.py \
  --data data/vn_street/data.yaml \
  --warmup-epochs 10 \
  --epochs 60 \
  --batch 16
```
* Nếu train trên Google Colab / máy chủ Linux có GPU: dùng `--export-only best.pt` sau khi tải `best.pt` về máy để xuất trực tiếp ra `app/assets/models/yolo26m_vn.onnx`.

### Bước 4: Kích hoạt ngay trong app & Web Demo
Khi file `app/assets/models/yolo26m_vn.onnx` có mặt:
- Trong **Flutter App**: vào **Cài đặt -> Thị giác & Cảnh phố -> Chọn `YOLO26m-VN — Đường phố Việt Nam (86 lớp)`**.
- Trong **Web Tester (`http://127.0.0.1:8765`)**: chọn nút **`YOLO26m-VN (86 lớp)`**.
