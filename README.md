# Flora

**FLORA: Folk Lore & Organic Remedies Archive**

A machine learning mobile app that identifies 10 medicinal plants of the Partido District, Camarines Sur, Philippines, from a scanned leaf. It shows each plant's traditional medicinal uses, its conservation status, and a 3D model you can explore and place in your space with AR.

Capstone project of the Lubi-Lubi Crew, BS Information Technology, Partido State University (2026).

## Download

Get the latest Android APK from [Releases](https://github.com/chrlsjhncrdv/flora/releases/latest).

## Features

- **Leaf scanning:** an on-device object detection model (YOLO26, TensorFlow Lite) finds and names the plant in the camera view.
- **Plant library:** all 27 medicinal plants from the source study, with their traditional uses, the illnesses each one treats, and the parts used. 10 of them can be identified by scanning.
- **Conservation status:** based on DENR DAO 2026-20.
- **3D plant models:** each of the 10 plants turns slowly on its pot. Drag to rotate, pinch to zoom, and tap a part like Leaves or Roots to zoom in on it.
- **AR view:** place the plant's 3D model on the floor through the camera, then take a photo or record a video.
- **Automatic updates:** new plant data, 3D models, and detection models download from Supabase without a new app version.

## The 10 plants Flora identifies

| Plant | Scientific name |
| --- | --- |
| Aritana | *Kalanchoe pinnata* |
| Artamisa | *Artemisia vulgaris* |
| Buyo | *Piper betle* |
| Guyabano | *Annona muricata* |
| Herba-buena | *Mentha arvensis* |
| Lakad bulan | *Blumea balsamifera* |
| Lemonsito | *Citrus microcarpa* |
| Mayana | *Plectranthus scutellarioides* |
| Oregano | *Plectranthus amboinicus* |
| Torog-torog | *Mimosa pudica* |

## Built with

Flutter and Dart, Kotlin (ARCore and SceneView for AR), TensorFlow Lite (YOLO26 detection model), Supabase, and model_viewer_plus for the 3D viewer. The 3D plant models were built with Python scripts in Blender.

## Run it yourself

You need the [Flutter SDK](https://docs.flutter.dev/get-started/install) and an Android phone (AR needs a phone that supports ARCore).

```
flutter pub get
flutter run
```

To build the APK:

```
flutter build apk --release
```

## Source study

Cerio, C. T. (2020). Albularyo Folk Healing: Cultural Beliefs on Healthcare Management in Partido District, Camarines Sur, Philippines. *JATI - Journal of Southeast Asian Studies, 25*(1), 210-237. https://doi.org/10.22452/jati.vol25no1.11

## Team

**Lubi-Lubi Crew**

- Charls John Clavo Cordova: developer and UI/UX designer
- Jose Greg Dojello Picaso: research paper
- Earl Francis Puerta Salvo: data lead
- Melchizedek Palmes Zamudio: documentation lead

Adviser: Charles Jamer

More about the project: [chrlsjhncrdv.github.io/portfolio/project-flora.html](https://chrlsjhncrdv.github.io/portfolio/project-flora.html)

## Note

The plant information in Flora is for learning about traditional plant knowledge. It is not medical advice.
