# Multimodal Emotion-Aware Music Recommendation System 🎵

A cross-platform application that recommends the perfect song based on the user's current emotional state. By combining facial expression recognition and natural language processing, this system understands deep emotional nuances and provides personalized music recommendations along with empathetic, AI-generated messages.

## 🌟 Key Features

- **Dual Interaction Modes**:
  - **Emotion Slider Mode (Manual)**: Users can manually adjust the intensity of various emotions (e.g., Happiness, Sadness, Anger) via sliders to get a precisely tailored song recommendation.
  - **Facial Detection & Text Mode (AI)**: Users upload a photo and write a short text about their current feelings. The system analyzes both the facial expression and the semantic meaning of the text to capture complex emotional states.
- **LLM Smart Recommendation**: Powered by OpenAI's GPT model, the system not only recommends a song but also generates a warm, empathetic reason explaining *why* this song fits the user's current mood.
- **Curated Song Database**: Features a custom database of 16 songs, each meticulously tagged with specific emotional keywords (e.g., nostalgia, struggle, relief, joy, confusion).

## 🛠️ Tech Stack

- **Frontend**: Flutter, Dart
- **Backend**: Python, Flask
- **AI / ML**: OpenCV, DeepFace (Facial Emotion Recognition), OpenAI API (`gpt-4o-mini` for Semantic Analysis & Recommendation)

## 📂 Project Structure

```text
Music_Recommendation_Project/
│
├── backend/                # Python Flask backend
│   ├── app.py              # Main application (API & LLM logic)
│   ├── requirements.txt    # Python dependencies
│   └── database.db         # SQLite database for songs (if applicable)
│
└── frontend/               # Flutter frontend
    ├── lib/
    │   └── main.dart       # Main Flutter application
    ├── pubspec.yaml        # Flutter dependencies
    └── assets/             # Images, fonts, etc.

🚀 Getting Started
Follow these instructions to set up and run the project on your local machine.

1. Backend Setup (Flask)
Ensure you have Python 3.8+ installed.
# Navigate to the backend directory
cd backend

# Install the required dependencies
pip install -r requirements.txt

# Set up your OpenAI API Key
# Open app.py and replace 'YOUR_OPENAI_API_KEY' with your actual key, 
# or set it as an environment variable.

# Run the Flask server
python app.py
The backend server will start running at http://127.0.0.1:5000.

2. Frontend Setup (Flutter)
Ensure you have the Flutter SDK installed and an emulator running (or a physical device connected).
# Navigate to the frontend directory
cd frontend

# Get Flutter dependencies
flutter pub get

# Run the Flutter app
flutter run

Note on Network Connection:

If you are using an Android Emulator, ensure the API endpoint in your Flutter code is set to http://10.0.2.2:5000.
If you are using a Physical Device, ensure both your computer and phone are on the same Wi-Fi network, and set the API endpoint to your computer's local IP address (e.g., http://192.168.1.X:5000).

💡 Usage
Launch the app.
Choose your preferred mode:
Slider Mode: Adjust the emotion sliders and tap "Recommend".
AI Mode: Tap the camera icon to take/upload a photo, type a brief message about how you feel, and tap "Recommend".
Wait a few seconds for the AI to process the inputs.
Enjoy your personalized song recommendation and read the empathetic message generated just for you!