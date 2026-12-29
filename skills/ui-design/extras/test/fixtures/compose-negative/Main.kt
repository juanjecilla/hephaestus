import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*

@Composable
fun GoodScreen() {
    Column {
        Text("Workspace")
        Text("Assign an owner before publishing.")
        Button(onClick = {}) { Text("Create task") }
        Icon(Icons.Filled.Check, contentDescription = "Saved")
    }
}
