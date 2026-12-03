import {sendPushToUser} from "../utils/pushHelper";
import {DocumentData} from "firebase-admin/firestore";

/**
 * Sends a push notification when a new inspection chat message is added.
 * @param {string} inspectionId The Firestore inspection document ID.
 * @param {DocumentData} before Document state before the write.
 * @param {DocumentData} after Document state after the write.
 */
export async function handleNewMessage(
  inspectionId: string,
  before: DocumentData,
  after: DocumentData
): Promise<void> {
  const afterMsgs = Array.isArray(after?.inspectionMessages) ?
    after.inspectionMessages :
    [];

  // Grab the very last message in the array (the one that was just added)
  const newMessage = afterMsgs[afterMsgs.length - 1];
  if (!newMessage) return;

  const senderId = newMessage.senderId;

  // Look for messageText to match the Flutter model
  const messageText = newMessage.messageText || "Sent a new message";

  // Grab the SECURITY IDs that C# piped in
  const inspectorSecurityId = after.inspectorSecurityUserId;
  const superSecurityId = after.superintendentSecurityUserId;

  let targetUserId: number | null = null;
  let senderName = "New Message";

  // Figure out who sent it, and route to the OTHER person
  if (senderId === inspectorSecurityId) {
    targetUserId = superSecurityId;
    senderName = after.inspector || "Inspector";
  } else if (senderId === superSecurityId) {
    targetUserId = inspectorSecurityId;
    senderName = after.superName || "Superintendent";
  }

  // If the senderId doesn't match either of our security IDs, abort
  if (!targetUserId) {
    console.log(
      `Sender ${senderId} didn't match Inspector ` +
      `(${inspectorSecurityId}) or Super (${superSecurityId}).`
    );
    return;
  }

  // Fire off the push notification using your reusable helper!
  await sendPushToUser(
    targetUserId,
    senderName,
    messageText,
    {
      type: "chat_message",
      inspectionId: inspectionId,
      locationId: after.locationId != null ? String(after.locationId) : "",
      inspectionType:
        after.inspectionType != null ?
          String(after.inspectionType) :
          "Inspection",
    }
  );
}
