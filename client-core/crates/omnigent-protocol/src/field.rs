//! Tri-state wire field distinguishing absent from explicit `null`.
use crate::wire_enum::impl_fns;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
pub enum Field<T> {
    #[default]
    Absent,
    Null,
    Present(T),
}
impl_fns! {
    Field<T> {
        #[must_use] pub const fn is_absent(&self) -> bool => matches!(self, Self::Absent);
        #[must_use] pub const fn is_reported(&self) -> bool => !self.is_absent();
        #[must_use] pub const fn value(&self) -> Option<&T> => match self { Self::Present(v) => Some(v), _ => None };
        #[must_use] pub fn into_value(self) -> Option<T> => match self { Self::Present(v) => Some(v), _ => None };
        pub fn apply_to(self, target: &mut Option<T>) => match self { Self::Absent => {} Self::Null => *target = None, Self::Present(v) => *target = Some(v) };
    }
}
impl<T> From<Option<T>> for Field<T> {
    fn from(value: Option<T>) -> Self {
        value.map_or(Self::Null, Self::Present)
    }
}
impl<T: Serialize> Serialize for Field<T> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        match self {
            Self::Present(v) => serializer.serialize_some(v),
            Self::Absent | Self::Null => serializer.serialize_none(),
        }
    }
}
impl<'de, T: Deserialize<'de>> Deserialize<'de> for Field<T> {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Option::<T>::deserialize(deserializer).map(Self::from)
    }
}
pub(crate) fn null_as_default<'de, D: Deserializer<'de>, T: Default + Deserialize<'de>>(
    d: D,
) -> Result<T, D::Error> {
    Option::<T>::deserialize(d).map(Option::unwrap_or_default)
}
#[expect(
    clippy::trivially_copy_pass_by_ref,
    reason = "serde's skip_serializing_if passes a reference"
)]
pub(crate) const fn is_false(value: &bool) -> bool {
    !*value
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::eqs;
    #[derive(Debug, Deserialize, Serialize, PartialEq)]
    struct Row {
        #[serde(default, skip_serializing_if = "Field::is_absent")]
        title: Field<String>,
    }
    #[test]
    fn field_conversions_round_trip_and_apply() {
        eqs! { (Field::Present(5).into_value(), Field::<i32>::Absent.into_value(), Field::<i32>::Null.into_value()) => (Some(5), None, None); }
        for (raw, want) in [
            ("{}", Field::Absent),
            (r#"{"title":null}"#, Field::Null),
            (r#"{"title":"x"}"#, Field::Present("x".into())),
        ] {
            let row: Row = serde_json::from_str(raw).unwrap();
            eqs! { (row.title.clone(), serde_json::to_string(&row).unwrap().as_str()) => (want, raw); }
        }
        let mut target = Some(1);
        for (field, want) in [
            (Field::Absent, Some(1)),
            (Field::Present(2), Some(2)),
            (Field::Null, None),
        ] {
            field.apply_to(&mut target);
            assert_eq!(target, want);
        }
    }
}
