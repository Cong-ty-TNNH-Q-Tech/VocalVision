import json
import re

# Load raw names
with open('o365_classes.json', 'r', encoding='utf-8') as f:
    raw_names = json.load(f)

# Comprehensive mapping for all 365 classes in Objects365 v2
# Each entry: (vi, heightM, danger, group, minConf, enabled, lowObstacle, overhead)
DATA = [
    # 0 - 24
    ("người", 1.65, 0.75, "moving", 0.25, True, False, False), # 0: Person
    ("giày thể thao", 0.15, 0.35, "stationary", 0.3, True, True, False), # 1: Sneakers
    ("cái ghế", 0.85, 0.5, "stationary", 0.3, True, True, False), # 2: Chair
    ("đôi giày", 0.15, 0.35, "stationary", 0.3, True, True, False), # 3: Other Shoes
    ("cái mũ", 0.2, 0.2, "stationary", 0.35, True, False, False), # 4: Hat
    ("ô tô", 1.5, 1.0, "moving", 0.25, True, False, False), # 5: Car
    ("đèn bàn", 0.5, 0.35, "stationary", 0.32, True, False, False), # 6: Lamp
    ("kính mắt", 0.05, 0.2, "stationary", 0.35, True, False, False), # 7: Glasses
    ("cái chai", 0.25, 0.25, "stationary", 0.32, True, True, False), # 8: Bottle
    ("bàn làm việc", 0.75, 0.55, "stationary", 0.3, True, True, False), # 9: Desk
    ("cái cốc", 0.12, 0.25, "stationary", 0.3, True, False, False), # 10: Cup
    ("cột đèn đường", 3.5, 0.5, "stationary", 0.35, True, False, True), # 11: Street Lights
    ("tủ kệ", 1.5, 0.6, "stationary", 0.3, True, False, False), # 12: Cabinet/shelf
    ("túi xách", 0.35, 0.35, "stationary", 0.32, True, True, False), # 13: Handbag/Satchel
    ("vòng tay", 0.05, 0.1, "stationary", 0.4, True, False, False), # 14: Bracelet
    ("cái đĩa", 0.05, 0.2, "stationary", 0.35, True, False, False), # 15: Plate
    ("tranh ảnh treo tường", 0.6, 0.25, "stationary", 0.35, True, False, True), # 16: Picture/Frame
    ("mũ bảo hiểm", 0.25, 0.3, "stationary", 0.32, True, False, False), # 17: Helmet
    ("cuốn sách", 0.25, 0.2, "stationary", 0.32, True, False, False), # 18: Book
    ("găng tay", 0.2, 0.15, "stationary", 0.35, True, False, False), # 19: Gloves
    ("hộp chứa đồ", 0.35, 0.35, "stationary", 0.32, True, True, False), # 20: Storage box
    ("thuyền", 1.5, 0.6, "moving", 0.35, True, False, False), # 21: Boat
    ("giày da", 0.15, 0.35, "stationary", 0.3, True, True, False), # 22: Leather Shoes
    ("bông hoa", 0.25, 0.15, "stationary", 0.35, True, False, False), # 23: Flower
    ("ghế băng", 0.75, 0.55, "stationary", 0.3, True, True, False), # 24: Bench
    # 25 - 49
    ("chậu cây", 0.8, 0.45, "stationary", 0.3, True, True, False), # 25: Potted Plant
    ("cái bát", 0.12, 0.2, "stationary", 0.35, True, False, False), # 26: Bowl/Basin
    ("lá cờ", 1.0, 0.2, "stationary", 0.35, True, False, False), # 27: Flag
    ("cái gối", 0.2, 0.2, "stationary", 0.35, True, False, False), # 28: Pillow
    ("ủng đi mưa", 0.35, 0.35, "stationary", 0.32, True, True, False), # 29: Boots
    ("lọ hoa", 0.3, 0.25, "stationary", 0.32, True, False, False), # 30: Vase
    ("micrô", 0.2, 0.2, "stationary", 0.35, True, False, False), # 31: Microphone
    ("dây chuyền", 0.1, 0.1, "stationary", 0.4, True, False, False), # 32: Necklace
    ("nhẫn", 0.02, 0.05, "stationary", 0.4, True, False, False), # 33: Ring
    ("ô tô đa dụng", 1.7, 1.0, "moving", 0.25, True, False, False), # 34: SUV
    ("ly rượu", 0.2, 0.25, "stationary", 0.35, True, False, False), # 35: Wine Glass
    ("thắt lưng", 0.05, 0.1, "stationary", 0.4, True, False, False), # 36: Belt
    ("màn hình tivi", 0.65, 0.5, "stationary", 0.3, True, False, True), # 37: Monitor/TV
    ("ba lô", 0.45, 0.3, "stationary", 0.32, True, True, False), # 38: Backpack
    ("cái ô", 0.9, 0.3, "stationary", 0.35, True, False, False), # 39: Umbrella
    ("đèn tín hiệu", 2.5, 0.6, "stationary", 0.3, True, False, True), # 40: Traffic Light
    ("cái loa", 0.35, 0.35, "stationary", 0.32, True, False, False), # 41: Speaker
    ("đồng hồ đeo tay", 0.05, 0.1, "stationary", 0.4, True, False, False), # 42: Watch
    ("cà vạt", 0.4, 0.05, "stationary", 0.4, True, False, False), # 43: Tie
    ("thùng rác", 0.6, 0.45, "stationary", 0.3, True, True, False), # 44: Trash bin Can
    ("dép lê", 0.08, 0.35, "stationary", 0.3, True, True, False), # 45: Slippers
    ("xe đạp", 1.2, 0.85, "moving", 0.28, True, False, False), # 46: Bicycle
    ("ghế đẩu", 0.45, 0.5, "stationary", 0.3, True, True, False), # 47: Stool
    ("cái xô", 0.4, 0.45, "stationary", 0.32, True, True, False), # 48: Barrel/bucket
    ("xe tải nhỏ", 2.0, 1.0, "moving", 0.25, True, False, False), # 49: Van
    # 50 - 74
    ("ghế sofa", 0.85, 0.55, "stationary", 0.3, True, True, False), # 50: Couch
    ("dép quai hậu", 0.1, 0.35, "stationary", 0.32, True, True, False), # 51: Sandals
    ("cái giỏ", 0.3, 0.35, "stationary", 0.35, True, True, False), # 52: Basket
    ("cái trống", 0.6, 0.35, "stationary", 0.35, True, False, False), # 53: Drum
    ("cây bút", 0.15, 0.15, "stationary", 0.35, True, False, False), # 54: Pen/Pencil
    ("xe buýt", 2.8, 1.0, "moving", 0.25, True, False, False), # 55: Bus
    ("con chim hoang", 0.3, 0.2, "moving", 0.35, True, False, False), # 56: Wild Bird
    ("giày cao gót", 0.18, 0.35, "stationary", 0.32, True, True, False), # 57: High Heels
    ("xe máy", 1.2, 0.95, "moving", 0.25, True, False, False), # 58: Motorcycle
    ("đàn ghi-ta", 1.0, 0.35, "stationary", 0.35, True, False, False), # 59: Guitar
    ("thảm trải sàn", 0.02, 0.35, "stationary", 0.3, True, True, False), # 60: Carpet
    ("điện thoại", 0.15, 0.35, "stationary", 0.25, True, False, False), # 61: Cell Phone
    ("bánh mì", 0.1, 0.15, "stationary", 0.35, True, False, False), # 62: Bread
    ("máy ảnh", 0.12, 0.3, "stationary", 0.32, True, False, False), # 63: Camera
    ("đồ hộp", 0.12, 0.2, "stationary", 0.35, True, False, False), # 64: Canned
    ("xe tải", 2.4, 1.0, "moving", 0.25, True, False, False), # 65: Truck
    ("cọc tiêu giao thông", 0.7, 0.6, "stationary", 0.3, True, True, False), # 66: Traffic cone
    ("chũm chọe", 0.3, 0.2, "stationary", 0.35, True, False, False), # 67: Cymbal
    ("phao cứu sinh", 0.6, 0.3, "stationary", 0.35, True, False, False), # 68: Lifesaver
    ("khăn tắm", 0.3, 0.15, "stationary", 0.35, True, False, False), # 69: Towel
    ("thú nhồi bông", 0.3, 0.25, "stationary", 0.35, True, True, False), # 70: Stuffed Toy
    ("cây nến", 0.15, 0.3, "stationary", 0.35, True, False, False), # 71: Candle
    ("thuyền buồm", 2.5, 0.6, "moving", 0.35, True, False, False), # 72: Sailboat
    ("laptop", 0.25, 0.35, "stationary", 0.28, True, False, False), # 73: Laptop
    ("mái hiên", 1.2, 0.6, "stationary", 0.3, True, False, True), # 74: Awning
    # 75 - 99
    ("cái giường", 0.55, 0.6, "stationary", 0.3, True, True, False), # 75: Bed
    ("vòi nước", 0.25, 0.3, "stationary", 0.35, True, False, False), # 76: Faucet
    ("lều cắm trại", 1.5, 0.5, "stationary", 0.32, True, False, False), # 77: Tent
    ("con ngựa", 1.5, 0.7, "moving", 0.3, True, False, False), # 78: Horse
    ("cái gương", 0.8, 0.4, "stationary", 0.32, True, False, False), # 79: Mirror
    ("ổ cắm điện", 0.1, 0.4, "stationary", 0.35, True, False, False), # 80: Power outlet
    ("bồn rửa", 0.4, 0.45, "stationary", 0.32, True, False, False), # 81: Sink
    ("quả táo", 0.08, 0.1, "stationary", 0.35, True, False, False), # 82: Apple
    ("máy điều hoà", 0.4, 0.45, "stationary", 0.3, True, False, True), # 83: Air Conditioner
    ("con dao", 0.25, 0.6, "stationary", 0.3, True, False, False), # 84: Knife
    ("gậy khúc côn cầu", 1.2, 0.35, "stationary", 0.35, True, False, False), # 85: Hockey Stick
    ("mái chèo", 1.4, 0.35, "stationary", 0.35, True, False, False), # 86: Paddle
    ("xe bán tải", 1.8, 1.0, "moving", 0.25, True, False, False), # 87: Pickup Truck
    ("cái nĩa", 0.18, 0.25, "stationary", 0.35, True, False, False), # 88: Fork
    ("biển báo giao thông", 1.8, 0.5, "stationary", 0.3, True, False, True), # 89: Traffic Sign
    ("quả bóng bay", 0.3, 0.1, "moving", 0.35, True, False, False), # 90: Balloon
    ("chân máy ảnh", 1.2, 0.45, "stationary", 0.32, True, True, False), # 91: Tripod
    ("con chó", 0.55, 0.55, "moving", 0.28, True, True, False), # 92: Dog
    ("cái thìa", 0.16, 0.15, "stationary", 0.35, True, False, False), # 93: Spoon
    ("đồng hồ treo tường", 0.3, 0.25, "stationary", 0.32, True, False, True), # 94: Clock
    ("nồi nấu ăn", 0.25, 0.3, "stationary", 0.32, True, False, False), # 95: Pot
    ("con bò", 1.4, 0.5, "moving", 0.3, True, False, False), # 96: Cow
    ("bánh ngọt", 0.15, 0.1, "stationary", 0.35, True, False, False), # 97: Cake
    ("bàn ăn", 0.75, 0.55, "stationary", 0.3, True, True, False), # 98: Dining Table
    ("con cừu", 0.9, 0.45, "moving", 0.35, True, False, False), # 99: Sheep
    # 100 - 124
    ("móc quần áo", 0.25, 0.2, "stationary", 0.35, True, False, False), # 100: Hanger
    ("bảng viết", 1.0, 0.35, "stationary", 0.32, True, False, True), # 101: Blackboard/Whiteboard
    ("khăn ăn", 0.1, 0.05, "stationary", 0.4, True, False, False), # 102: Napkin
    ("con cá", 0.25, 0.2, "moving", 0.35, True, False, False), # 103: Other Fish
    ("quả cam", 0.08, 0.1, "stationary", 0.35, True, False, False), # 104: Orange/Tangerine
    ("đồ dùng vệ sinh", 0.2, 0.2, "stationary", 0.35, True, False, False), # 105: Toiletry
    ("bàn phím", 0.05, 0.3, "stationary", 0.28, True, False, False), # 106: Keyboard
    ("quả cà chua", 0.08, 0.1, "stationary", 0.35, True, False, False), # 107: Tomato
    ("đèn lồng", 0.4, 0.3, "stationary", 0.35, True, False, True), # 108: Lantern
    ("xe công trình", 2.8, 1.0, "moving", 0.25, True, False, False), # 109: Machinery Vehicle
    ("cái quạt", 0.6, 0.45, "stationary", 0.3, True, True, False), # 110: Fan
    ("rau xanh", 0.2, 0.1, "stationary", 0.35, True, False, False), # 111: Green Vegetables
    ("quả chuối", 0.15, 0.1, "stationary", 0.35, True, False, False), # 112: Banana
    ("găng bóng chày", 0.25, 0.2, "stationary", 0.35, True, False, False), # 113: Baseball Glove
    ("máy bay", 3.5, 0.5, "moving", 0.35, True, False, False), # 114: Airplane
    ("con chuột", 0.05, 0.35, "stationary", 0.25, True, False, False), # 115: Mouse
    ("tàu hoả", 3.2, 1.0, "moving", 0.25, True, False, False), # 116: Train
    ("quả bí ngô", 0.25, 0.2, "stationary", 0.35, True, True, False), # 117: Pumpkin
    ("quả bóng đá", 0.22, 0.4, "stationary", 0.3, True, True, False), # 118: Soccer
    ("ván trượt tuyết", 1.5, 0.4, "stationary", 0.35, True, False, False), # 119: Skiboard
    ("va li", 0.7, 0.45, "stationary", 0.3, True, True, False), # 120: Luggage
    ("tủ đầu giường", 0.5, 0.5, "stationary", 0.3, True, True, False), # 121: Nightstand
    ("ấm trà", 0.18, 0.3, "stationary", 0.32, True, False, False), # 122: Tea pot
    ("điện thoại bàn", 0.15, 0.3, "stationary", 0.3, True, False, False), # 123: Telephone
    ("xe đẩy hàng", 1.0, 0.6, "moving", 0.3, True, True, False), # 124: Trolley
    # 125 - 149
    ("tai nghe chụp tai", 0.2, 0.25, "stationary", 0.3, True, False, False), # 125: Head Phone
    ("xe thể thao", 1.3, 1.0, "moving", 0.25, True, False, False), # 126: Sports Car
    ("biển báo dừng", 1.8, 0.5, "stationary", 0.3, True, False, True), # 127: Stop Sign
    ("món tráng miệng", 0.1, 0.1, "stationary", 0.35, True, False, False), # 128: Dessert
    ("xe trượt scooter", 0.9, 0.7, "moving", 0.3, True, True, False), # 129: Scooter
    ("xe đẩy em bé", 1.0, 0.8, "moving", 0.28, True, True, False), # 130: Stroller
    ("cần cẩu", 5.0, 0.9, "moving", 0.25, True, False, False), # 131: Crane
    ("điều khiển", 0.05, 0.25, "stationary", 0.3, True, False, False), # 132: Remote
    ("tủ lạnh", 1.8, 0.7, "stationary", 0.28, True, False, False), # 133: Refrigerator
    ("lò nướng", 0.6, 0.5, "stationary", 0.32, True, False, False), # 134: Oven
    ("quả chanh", 0.06, 0.1, "stationary", 0.35, True, False, False), # 135: Lemon
    ("con vịt", 0.35, 0.3, "moving", 0.32, True, True, False), # 136: Duck
    ("gậy bóng chày", 0.9, 0.4, "stationary", 0.35, True, False, False), # 137: Baseball Bat
    ("camera an ninh", 0.15, 0.3, "stationary", 0.35, True, False, True), # 138: Surveillance Camera
    ("con mèo", 0.28, 0.4, "moving", 0.3, True, True, False), # 139: Cat
    ("bình nước", 0.25, 0.25, "stationary", 0.32, True, False, False), # 140: Jug
    ("súp lơ", 0.15, 0.1, "stationary", 0.35, True, False, False), # 141: Broccoli
    ("đàn piano", 1.2, 0.6, "stationary", 0.3, True, False, False), # 142: Piano
    ("bánh pizza", 0.05, 0.1, "stationary", 0.35, True, False, False), # 143: Pizza
    ("con voi", 2.8, 0.8, "moving", 0.3, True, False, False), # 144: Elephant
    ("ván trượt pa-tin", 0.15, 0.5, "stationary", 0.3, True, True, False), # 145: Skateboard
    ("ván lướt sóng", 1.8, 0.4, "stationary", 0.35, True, False, False), # 146: Surfboard
    ("khẩu súng", 0.25, 0.95, "stationary", 0.35, True, False, False), # 147: Gun
    ("giày trượt băng", 0.25, 0.35, "stationary", 0.32, True, True, False), # 148: Skating and Skiing shoes
    ("bếp ga", 0.3, 0.55, "stationary", 0.32, True, False, False), # 149: Gas stove
    # 150 - 174
    ("bánh donut", 0.05, 0.1, "stationary", 0.35, True, False, False), # 150: Donut
    ("nơ cổ", 0.08, 0.05, "stationary", 0.4, True, False, False), # 151: Bow Tie
    ("củ cà rốt", 0.15, 0.1, "stationary", 0.35, True, False, False), # 152: Carrot
    ("bồn cầu", 0.45, 0.5, "stationary", 0.3, True, True, False), # 153: Toilet
    ("con diều", 0.8, 0.2, "moving", 0.35, True, False, False), # 154: Kite
    ("quả dâu tây", 0.04, 0.1, "stationary", 0.35, True, False, False), # 155: Strawberry
    ("quả bóng", 0.2, 0.35, "stationary", 0.3, True, True, False), # 156: Other Balls
    ("cái xẻng", 1.0, 0.45, "stationary", 0.32, True, False, False), # 157: Shovel
    ("quả ớt", 0.08, 0.1, "stationary", 0.35, True, False, False), # 158: Pepper
    ("cây máy tính", 0.45, 0.45, "stationary", 0.3, True, True, False), # 159: Computer Box
    ("cuộn giấy vệ sinh", 0.12, 0.15, "stationary", 0.35, True, False, False), # 160: Toilet Paper
    ("nước tẩy rửa", 0.25, 0.35, "stationary", 0.35, True, False, False), # 161: Cleaning Products
    ("đôi đũa", 0.22, 0.15, "stationary", 0.35, True, False, False), # 162: Chopsticks
    ("lò vi sóng", 0.35, 0.4, "stationary", 0.32, True, False, False), # 163: Microwave
    ("chim bồ câu", 0.25, 0.25, "moving", 0.32, True, True, False), # 164: Pigeon
    ("quả bóng chày", 0.08, 0.2, "stationary", 0.35, True, False, False), # 165: Baseball
    ("cái thớt", 0.05, 0.2, "stationary", 0.35, True, False, False), # 166: Cutting/chopping Board
    ("bàn trà", 0.45, 0.5, "stationary", 0.3, True, True, False), # 167: Coffee Table
    ("bàn cạnh giường", 0.6, 0.5, "stationary", 0.3, True, True, False), # 168: Side Table
    ("cái kéo", 0.15, 0.35, "stationary", 0.32, True, False, False), # 169: Scissors
    ("bút lông dạ", 0.14, 0.1, "stationary", 0.35, True, False, False), # 170: Marker
    ("bánh nướng", 0.08, 0.1, "stationary", 0.35, True, False, False), # 171: Pie
    ("cái thang", 2.0, 0.7, "stationary", 0.28, True, True, False), # 172: Ladder
    ("ván trượt tuyết bản rộng", 1.4, 0.4, "stationary", 0.35, True, False, False), # 173: Snowboard
    ("bánh quy", 0.05, 0.1, "stationary", 0.35, True, False, False), # 174: Cookies
    # 175 - 199
    ("lò sưởi", 0.7, 0.55, "stationary", 0.32, True, False, False), # 175: Radiator
    ("trụ cứu hoả", 0.7, 0.6, "stationary", 0.3, True, True, False), # 176: Fire Hydrant
    ("quả bóng rổ", 0.24, 0.4, "stationary", 0.3, True, True, False), # 177: Basketball
    ("ngựa vằn", 1.4, 0.6, "moving", 0.3, True, False, False), # 178: Zebra
    ("chùm nho", 0.12, 0.1, "stationary", 0.35, True, False, False), # 179: Grape
    ("hươu cao cổ", 4.2, 0.6, "moving", 0.3, True, False, False), # 180: Giraffe
    ("củ khoai tây", 0.08, 0.1, "stationary", 0.35, True, False, False), # 181: Potato
    ("xúc xích", 0.12, 0.1, "stationary", 0.35, True, False, False), # 182: Sausage
    ("xe ba bánh", 0.7, 0.7, "moving", 0.3, True, True, False), # 183: Tricycle
    ("đàn vi-ô-lông", 0.6, 0.3, "stationary", 0.35, True, False, False), # 184: Violin
    ("quả trứng", 0.06, 0.1, "stationary", 0.35, True, False, False), # 185: Egg
    ("bình chữa cháy", 0.6, 0.55, "stationary", 0.3, True, True, False), # 186: Fire Extinguisher
    ("kẹo ngọt", 0.03, 0.05, "stationary", 0.4, True, False, False), # 187: Candy
    ("xe cứu hoả", 3.0, 1.0, "moving", 0.25, True, False, False), # 188: Fire Truck
    ("bàn bi-a", 0.85, 0.55, "stationary", 0.3, True, True, False), # 189: Billiards
    ("bộ đổi điện", 0.1, 0.3, "stationary", 0.35, True, False, False), # 190: Converter
    ("bồn tắm", 0.55, 0.55, "stationary", 0.3, True, True, False), # 191: Bathtub
    ("xe lăn", 1.0, 0.7, "moving", 0.28, True, True, False), # 192: Wheelchair
    ("gậy đánh gôn", 1.0, 0.35, "stationary", 0.35, True, False, False), # 193: Golf Club
    ("cặp tài liệu", 0.35, 0.35, "stationary", 0.32, True, True, False), # 194: Briefcase
    ("quả dưa chuột", 0.18, 0.1, "stationary", 0.35, True, False, False), # 195: Cucumber
    ("điếu thuốc lá", 0.08, 0.1, "stationary", 0.4, True, False, False), # 196: Cigar/Cigarette
    ("cọ sơn", 0.25, 0.15, "stationary", 0.35, True, False, False), # 197: Paint Brush
    ("quả lê", 0.1, 0.1, "stationary", 0.35, True, False, False), # 198: Pear
    ("xe tải hạng nặng", 3.2, 1.0, "moving", 0.25, True, False, False), # 199: Heavy Truck
    # 200 - 224
    ("bánh hăm-bơ-gơ", 0.1, 0.1, "stationary", 0.35, True, False, False), # 200: Hamburger
    ("máy hút mùi", 0.4, 0.4, "stationary", 0.35, True, False, True), # 201: Extractor
    ("dây điện nối dài", 0.05, 0.45, "stationary", 0.3, True, True, False), # 202: Extension Cord
    ("cái kẹp", 0.25, 0.2, "stationary", 0.35, True, False, False), # 203: Tong
    ("vợt tennis", 0.7, 0.35, "stationary", 0.35, True, False, False), # 204: Tennis Racket
    ("bìa hồ sơ", 0.3, 0.15, "stationary", 0.35, True, False, False), # 205: Folder
    ("quả bóng bầu dục", 0.28, 0.35, "stationary", 0.32, True, True, False), # 206: American Football
    ("tai nghe", 0.05, 0.2, "stationary", 0.35, True, False, False), # 207: earphone
    ("khẩu trang", 0.12, 0.1, "stationary", 0.35, True, False, False), # 208: Mask
    ("ấm đun nước", 0.25, 0.35, "stationary", 0.32, True, False, False), # 209: Kettle
    ("quả bóng tennis", 0.07, 0.25, "stationary", 0.35, True, True, False), # 210: Tennis
    ("tàu thuỷ", 8.0, 0.7, "moving", 0.3, True, False, False), # 211: Ship
    ("xích đu", 2.0, 0.6, "moving", 0.32, True, False, False), # 212: Swing
    ("máy pha cà phê", 0.35, 0.35, "stationary", 0.32, True, False, False), # 213: Coffee Machine
    ("cầu trượt", 2.0, 0.6, "stationary", 0.32, True, False, False), # 214: Slide
    ("xe ngựa kéo", 2.2, 0.8, "moving", 0.28, True, False, False), # 215: Carriage
    ("củ hành tây", 0.08, 0.1, "stationary", 0.35, True, False, False), # 216: Onion
    ("đậu cô ve", 0.12, 0.1, "stationary", 0.35, True, False, False), # 217: Green beans
    ("máy chiếu", 0.15, 0.35, "stationary", 0.35, True, False, True), # 218: Projector
    ("đĩa ném", 0.05, 0.25, "stationary", 0.35, True, False, False), # 219: Frisbee
    ("máy giặt", 0.9, 0.6, "stationary", 0.3, True, False, False), # 220: Washing Machine/Drying Machine
    ("con gà", 0.35, 0.35, "moving", 0.3, True, True, False), # 221: Chicken
    ("máy in", 0.3, 0.4, "stationary", 0.32, True, False, False), # 222: Printer
    ("quả dưa hấu", 0.25, 0.2, "stationary", 0.35, True, True, False), # 223: Watermelon
    ("kèn xắc-xô-phôn", 0.8, 0.35, "stationary", 0.35, True, False, False), # 224: Saxophone
    # 225 - 249
    ("hộp khăn giấy", 0.12, 0.15, "stationary", 0.35, True, False, False), # 225: Tissue
    ("bàn chải", 0.18, 0.15, "stationary", 0.35, True, False, False), # 226: Toothbrush
    ("que kem", 0.15, 0.1, "stationary", 0.35, True, False, False), # 227: Ice cream
    ("khinh khí cầu", 10.0, 0.3, "moving", 0.35, True, False, False), # 228: Hot-air balloon
    ("đàn xen-lô", 1.2, 0.4, "stationary", 0.35, True, False, False), # 229: Cello
    ("khoai tây chiên", 0.1, 0.1, "stationary", 0.35, True, False, False), # 230: French Fries
    ("cái cân", 0.08, 0.35, "stationary", 0.32, True, True, False), # 231: Scale
    ("cúp thưởng", 0.35, 0.2, "stationary", 0.35, True, False, False), # 232: Trophy
    ("bắp cải", 0.2, 0.1, "stationary", 0.35, True, False, False), # 233: Cabbage
    ("bánh mì xúc xích", 0.08, 0.1, "stationary", 0.35, True, False, False), # 234: Hot dog
    ("máy xay sinh tố", 0.35, 0.35, "stationary", 0.32, True, False, False), # 235: Blender
    ("quả đào", 0.08, 0.1, "stationary", 0.35, True, False, False), # 236: Peach
    ("bát cơm", 0.1, 0.1, "stationary", 0.35, True, False, False), # 237: Rice
    ("ví tiền", 0.12, 0.25, "stationary", 0.32, True, False, False), # 238: Wallet/Purse
    ("quả bóng chuyền", 0.21, 0.35, "stationary", 0.3, True, True, False), # 239: Volleyball
    ("con hươu", 1.3, 0.5, "moving", 0.3, True, False, False), # 240: Deer
    ("con ngỗng", 0.6, 0.4, "moving", 0.32, True, True, False), # 241: Goose
    ("cuộn băng dính", 0.06, 0.15, "stationary", 0.35, True, False, False), # 242: Tape
    ("máy tính bảng", 0.22, 0.3, "stationary", 0.28, True, False, False), # 243: Tablet
    ("mỹ phẩm", 0.12, 0.15, "stationary", 0.35, True, False, False), # 244: Cosmetics
    ("kèn trôm-pét", 0.5, 0.3, "stationary", 0.35, True, False, False), # 245: Trumpet
    ("quả dứa", 0.25, 0.15, "stationary", 0.35, True, False, False), # 246: Pineapple
    ("quả bóng gôn", 0.04, 0.2, "stationary", 0.4, True, False, False), # 247: Golf Ball
    ("xe cứu thương", 2.3, 1.0, "moving", 0.25, True, False, False), # 248: Ambulance
    ("cột thu phí đỗ xe", 1.4, 0.55, "stationary", 0.32, True, False, False), # 249: Parking meter
    # 250 - 274
    ("quả xoài", 0.12, 0.1, "stationary", 0.35, True, False, False), # 250: Mango
    ("chìa khoá", 0.06, 0.25, "stationary", 0.25, True, False, False), # 251: Key
    ("rào cản", 0.9, 0.7, "stationary", 0.3, True, True, False), # 252: Hurdle
    ("cần câu cá", 1.8, 0.35, "stationary", 0.35, True, False, False), # 253: Fishing Rod
    ("huy chương", 0.08, 0.1, "stationary", 0.4, True, False, False), # 254: Medal
    ("cây sáo", 0.5, 0.2, "stationary", 0.35, True, False, False), # 255: Flute
    ("bàn chải quét", 0.2, 0.2, "stationary", 0.35, True, False, False), # 256: Brush
    ("chim cánh cụt", 0.7, 0.35, "moving", 0.32, True, True, False), # 257: Penguin
    ("loa cầm tay", 0.25, 0.3, "stationary", 0.32, True, False, False), # 258: Megaphone
    ("bắp ngô", 0.2, 0.1, "stationary", 0.35, True, False, False), # 259: Corn
    ("rau xà lách", 0.18, 0.1, "stationary", 0.35, True, False, False), # 260: Lettuce
    ("củ tỏi", 0.06, 0.1, "stationary", 0.35, True, False, False), # 261: Garlic
    ("thiên nga", 0.8, 0.4, "moving", 0.32, True, False, False), # 262: Swan
    ("máy bay trực thăng", 3.5, 0.7, "moving", 0.3, True, False, False), # 263: Helicopter
    ("hành lá", 0.3, 0.1, "stationary", 0.35, True, False, False), # 264: Green Onion
    ("bánh mì kẹp", 0.08, 0.1, "stationary", 0.35, True, False, False), # 265: Sandwich
    ("hạt ngũ cốc", 0.03, 0.05, "stationary", 0.4, True, False, False), # 266: Nuts
    ("biển giới hạn tốc độ", 1.8, 0.5, "stationary", 0.3, True, False, True), # 267: Speed Limit Sign
    ("bếp từ", 0.08, 0.45, "stationary", 0.32, True, False, False), # 268: Induction Cooker
    ("cái chổi", 1.2, 0.35, "stationary", 0.32, True, True, False), # 269: Broom
    ("kèn trom-bon", 1.2, 0.35, "stationary", 0.35, True, False, False), # 270: Trombone
    ("quả mận", 0.05, 0.1, "stationary", 0.35, True, False, False), # 271: Plum
    ("xe xích lô", 1.5, 0.85, "moving", 0.28, True, False, False), # 272: Rickshaw
    ("con cá vàng", 0.1, 0.1, "moving", 0.35, True, False, False), # 273: Goldfish
    ("quả kiwi", 0.06, 0.1, "stationary", 0.35, True, False, False), # 274: Kiwi fruit
    # 275 - 299
    ("cục phát wifi", 0.15, 0.3, "stationary", 0.3, True, False, False), # 275: Router/modem
    ("lá bài tây", 0.09, 0.05, "stationary", 0.4, True, False, False), # 276: Poker Card
    ("máy nướng bánh mì", 0.2, 0.35, "stationary", 0.32, True, False, False), # 277: Toaster
    ("con tôm", 0.1, 0.15, "stationary", 0.35, True, False, False), # 278: Shrimp
    ("món su-si", 0.05, 0.1, "stationary", 0.35, True, False, False), # 279: Sushi
    ("phô mai", 0.08, 0.1, "stationary", 0.35, True, False, False), # 280: Cheese
    ("giấy ghi chú", 0.08, 0.05, "stationary", 0.4, True, False, False), # 281: Notepaper
    ("quả anh đào", 0.03, 0.05, "stationary", 0.4, True, False, False), # 282: Cherry
    ("cái kìm", 0.18, 0.3, "stationary", 0.32, True, False, False), # 283: Pliers
    ("đĩa CD", 0.12, 0.1, "stationary", 0.35, True, False, False), # 284: CD
    ("mì ý", 0.08, 0.1, "stationary", 0.35, True, False, False), # 285: Pasta
    ("cây búa", 0.3, 0.45, "stationary", 0.3, True, False, False), # 286: Hammer
    ("gậy bi-a", 1.4, 0.35, "stationary", 0.35, True, False, False), # 287: Cue
    ("quả bơ", 0.1, 0.1, "stationary", 0.35, True, False, False), # 288: Avocado
    ("dưa lưới", 0.2, 0.15, "stationary", 0.35, True, False, False), # 289: Hami melon
    ("bình giữ nhiệt", 0.25, 0.25, "stationary", 0.32, True, False, False), # 290: Flask
    ("cây nấm", 0.08, 0.1, "stationary", 0.35, True, False, False), # 291: Mushroom
    ("tua vít", 0.18, 0.3, "stationary", 0.32, True, False, False), # 292: Screwdriver
    ("bánh xà phòng", 0.05, 0.2, "stationary", 0.35, True, True, False), # 293: Soap
    ("máy ghi âm", 0.12, 0.2, "stationary", 0.35, True, False, False), # 294: Recorder
    ("con gấu", 1.8, 0.9, "moving", 0.3, True, False, False), # 295: Bear
    ("quả cà tím", 0.15, 0.1, "stationary", 0.35, True, False, False), # 296: Eggplant
    ("miếng xoá bảng", 0.06, 0.1, "stationary", 0.35, True, False, False), # 297: Board Eraser
    ("quả dừa", 0.2, 0.2, "stationary", 0.35, True, True, False), # 298: Coconut
    ("thước đo", 0.05, 0.15, "stationary", 0.35, True, False, False), # 299: Tape Measure/Ruler
    # 300 - 324
    ("con lợn", 0.7, 0.5, "moving", 0.3, True, True, False), # 300: Pig
    ("vòi hoa sen", 0.25, 0.3, "stationary", 0.35, True, False, True), # 301: Showerhead
    ("quả địa cầu", 0.35, 0.25, "stationary", 0.35, True, False, False), # 302: Globe
    ("khoai tây chiên giòn", 0.15, 0.1, "stationary", 0.35, True, False, False), # 303: Chips
    ("miếng bít tết", 0.04, 0.1, "stationary", 0.35, True, False, False), # 304: Steak
    ("biển báo người đi bộ", 1.8, 0.5, "stationary", 0.3, True, False, True), # 305: Crosswalk Sign
    ("dập ghim", 0.08, 0.2, "stationary", 0.35, True, False, False), # 306: Stapler
    ("con lạc đà", 2.0, 0.6, "moving", 0.3, True, False, False), # 307: Camel
    ("xe đua F1", 1.0, 1.0, "moving", 0.25, True, False, False), # 308: Formula 1
    ("quả lựu", 0.1, 0.1, "stationary", 0.35, True, False, False), # 309: Pomegranate
    ("máy rửa bát", 0.85, 0.55, "stationary", 0.3, True, False, False), # 310: Dishwasher
    ("con cua", 0.15, 0.3, "moving", 0.35, True, True, False), # 311: Crab
    ("xe thăng bằng", 0.2, 0.6, "moving", 0.3, True, True, False), # 312: Hoverboard
    ("thịt viên", 0.04, 0.05, "stationary", 0.4, True, False, False), # 313: Meatball
    ("nồi cơm điện", 0.28, 0.4, "stationary", 0.3, True, False, False), # 314: Rice Cooker
    ("kèn tu-ba", 1.0, 0.4, "stationary", 0.35, True, False, False), # 315: Tuba
    ("máy tính cầm tay", 0.05, 0.2, "stationary", 0.35, True, False, False), # 316: Calculator
    ("quả đu đủ", 0.2, 0.15, "stationary", 0.35, True, False, False), # 317: Papaya
    ("con linh dương", 1.2, 0.5, "moving", 0.3, True, False, False), # 318: Antelope
    ("con vẹt", 0.3, 0.25, "moving", 0.32, True, False, False), # 319: Parrot
    ("hải cẩu", 0.8, 0.5, "moving", 0.32, True, False, False), # 320: Seal
    ("con bướm", 0.08, 0.1, "moving", 0.35, True, False, False), # 321: Butterfly
    ("quả tạ tay", 0.15, 0.45, "stationary", 0.3, True, True, False), # 322: Dumbbell
    ("con lừa", 1.2, 0.5, "moving", 0.3, True, False, False), # 323: Donkey
    ("sư tử", 1.2, 0.95, "moving", 0.28, True, False, False), # 324: Lion
    # 325 - 349
    ("bồn tiểu nam", 0.6, 0.45, "stationary", 0.32, True, False, False), # 325: Urinal
    ("cá heo", 1.5, 0.5, "moving", 0.32, True, False, False), # 326: Dolphin
    ("máy khoan điện", 0.25, 0.55, "stationary", 0.3, True, False, False), # 327: Electric Drill
    ("máy sấy tóc", 0.22, 0.3, "stationary", 0.32, True, False, False), # 328: Hair Dryer
    ("bánh trứng", 0.05, 0.1, "stationary", 0.35, True, False, False), # 329: Egg tart
    ("con sứa", 0.3, 0.4, "moving", 0.35, True, False, False), # 330: Jellyfish
    ("máy chạy bộ", 1.3, 0.65, "stationary", 0.3, True, True, False), # 331: Treadmill
    ("bật lửa", 0.08, 0.3, "stationary", 0.35, True, False, False), # 332: Lighter
    ("quả bưởi", 0.18, 0.15, "stationary", 0.35, True, False, False), # 333: Grapefruit
    ("bàn cờ", 0.05, 0.2, "stationary", 0.35, True, False, False), # 334: Game board
    ("cây lau nhà", 1.3, 0.4, "stationary", 0.32, True, True, False), # 335: Mop
    ("củ cải trắng", 0.2, 0.1, "stationary", 0.35, True, False, False), # 336: Radish
    ("bánh bao", 0.08, 0.1, "stationary", 0.35, True, False, False), # 337: Baozi
    ("bia bắn", 0.8, 0.2, "stationary", 0.35, True, False, False), # 338: Target
    ("kèn Pháp", 0.6, 0.35, "stationary", 0.35, True, False, False), # 339: French horn
    ("nem rán", 0.05, 0.1, "stationary", 0.35, True, False, False), # 340: Spring Rolls
    ("con khỉ", 0.7, 0.5, "moving", 0.3, True, False, False), # 341: Monkey
    ("con thỏ", 0.3, 0.3, "moving", 0.32, True, True, False), # 342: Rabbit
    ("hộp bút", 0.08, 0.15, "stationary", 0.35, True, False, False), # 343: Pencil Case
    ("bò Tây Tạng", 1.6, 0.6, "moving", 0.3, True, False, False), # 344: Yak
    ("bắp cải tím", 0.18, 0.1, "stationary", 0.35, True, False, False), # 345: Red Cabbage
    ("ống nhòm", 0.15, 0.2, "stationary", 0.35, True, False, False), # 346: Binoculars
    ("măng tây", 0.2, 0.1, "stationary", 0.35, True, False, False), # 347: Asparagus
    ("thanh đòn tạ", 0.25, 0.55, "stationary", 0.3, True, True, False), # 348: Barbell
    ("sò điệp", 0.08, 0.1, "stationary", 0.35, True, False, False), # 349: Scallop
    # 350 - 364
    ("bát mì", 0.12, 0.1, "stationary", 0.35, True, False, False), # 350: Noddles
    ("cái lược", 0.15, 0.1, "stationary", 0.35, True, False, False), # 351: Comb
    ("bánh sủi cảo", 0.05, 0.1, "stationary", 0.35, True, False, False), # 352: Dumpling
    ("con hàu", 0.08, 0.1, "stationary", 0.35, True, False, False), # 353: Oyster
    ("vợt bóng bàn", 0.25, 0.25, "stationary", 0.35, True, False, False), # 354: Table Tennis paddle
    ("cọ trang điểm", 0.15, 0.1, "stationary", 0.35, True, False, False), # 355: Cosmetics Brush/Eyeliner Pencil
    ("máy cưa xích", 0.4, 0.85, "stationary", 0.3, True, False, False), # 356: Chainsaw
    ("cục tẩy", 0.04, 0.05, "stationary", 0.4, True, False, False), # 357: Eraser
    ("tôm hùm", 0.25, 0.35, "stationary", 0.35, True, True, False), # 358: Lobster
    ("quả sầu riêng", 0.25, 0.3, "stationary", 0.32, True, True, False), # 359: Durian
    ("quả đậu bắp", 0.12, 0.1, "stationary", 0.35, True, False, False), # 360: Okra
    ("thỏi son", 0.08, 0.1, "stationary", 0.35, True, False, False), # 361: Lipstick
    ("gương trang điểm", 0.15, 0.2, "stationary", 0.35, True, False, False), # 362: Cosmetics Mirror
    ("tạ đá băng", 0.15, 0.45, "stationary", 0.32, True, True, False), # 363: Curling
    ("bàn bóng bàn", 0.76, 0.55, "stationary", 0.3, True, True, False), # 364: Table Tennis
]

assert len(DATA) == 365, f"Expected 365 classes in DATA, got {len(DATA)}"

def make_key(raw: str) -> str:
    # replace / and space with _
    s = raw.lower().replace('/', '_').replace(' ', '_').replace('-', '_')
    # remove punctuation
    s = re.sub(r'[^a-z0-9_]', '', s)
    s = re.sub(r'_+', '_', s).strip('_')
    return s

lines = [
    "// Sinh tu dong cho bo du lieu Objects365 v2 (365 lop).",
    "// Toan bo lop vat the thuc te phuc vu can bang canh bao va nhan dien chi tiet.",
    "",
    "import 'class_spec.dart';",
    "",
    "/// Bang 365 lop Objects365 v2 day du voi ten tieng Viet va dac tinh vat ly.",
    "const List<ClassSpec> kObjects365Registry = [",
]

for idx, (raw, row) in enumerate(zip(raw_names, DATA)):
    vi, heightM, danger, group, minConf, enabled, lowObstacle, overhead = row
    key = make_key(raw)
    grp_str = f"MotionGroup.{group}"
    en_clean = raw.replace("'", "\\'")
    lines.append(
        f"  ClassSpec(cocoId: {idx}, key: '{key}', vi: '{vi}', en: '{en_clean}', "
        f"heightM: {heightM}, danger: {danger}, group: {grp_str}, minConf: {minConf}, "
        f"enabled: {'true' if enabled else 'false'}, lowObstacle: {'true' if lowObstacle else 'false'}, "
        f"overhead: {'true' if overhead else 'false'}),"
    )

lines.append("  ClassSpec(cocoId: -1, key: 'object', vi: 'vật cản', en: 'object', heightM: 0.8, danger: 0.4, group: MotionGroup.stationary, minConf: 0.4, enabled: true, lowObstacle: false, overhead: false),")
lines.append("];")
lines.append("")

out_path = 'app/lib/engine/classes_o365.dart'
with open(out_path, 'w', encoding='utf-8') as f:
    f.write('\n'.join(lines) + '\n')

print(f"Successfully generated {out_path} with {len(DATA)} classes!")
