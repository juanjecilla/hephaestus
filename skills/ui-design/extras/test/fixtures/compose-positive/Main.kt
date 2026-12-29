import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material3.*
import android.widget.Toast

@Composable
fun BadScreen(context: Context) {
    val transition = rememberInfiniteTransition(label = "pulse")
    Box(Modifier.background(Brush.horizontalGradient(listOf(Color.Red, Color.Blue))))
    Button(onClick = {}) { Text("Submit") }
    Icon(Icons.Filled.AutoAwesome, contentDescription = "Submit")
    Text("Fast · Simple")
    Text("01")
    Text("Trusted by 10,000+ happy customers")
    Text("Seamless workflows that supercharge your team")
    Text("Oops! Something went wrong.")
    Text("Good morning, Alex")
    Toast.makeText(context, "Saved", Toast.LENGTH_SHORT).show()
}
